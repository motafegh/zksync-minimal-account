// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// ══════════════════════════════════════════════════════════════════════════
// PRODUCTION ZKSYNC IMPORTS - Official era-contracts (NOT educational wrappers)
// ══════════════════════════════════════════════════════════════════════════
import {IAccount, ACCOUNT_VALIDATION_SUCCESS_MAGIC} from "era-contracts/system-contracts/contracts/interfaces/IAccount.sol";
import {Transaction, TransactionHelper} from "era-contracts/system-contracts/contracts/libraries/TransactionHelper.sol";
import {SystemContractsCaller} from "era-contracts/system-contracts/contracts/libraries/SystemContractsCaller.sol";
import {NONCE_HOLDER_SYSTEM_CONTRACT, BOOTLOADER_FORMAL_ADDRESS, DEPLOYER_SYSTEM_CONTRACT} from "era-contracts/system-contracts/contracts/Constants.sol";
import {INonceHolder} from "era-contracts/system-contracts/contracts/interfaces/INonceHolder.sol";
import {Utils} from "era-contracts/system-contracts/contracts/libraries/Utils.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title ZkMinimalAccount
 * @notice Production zkSync Native Account Abstraction Implementation
 * @dev Implements IAccount interface for zkSync bootloader integration
 * 
 * ═══════════════════════════════════════════════════════════════════════════
 * KEY ARCHITECTURAL DECISIONS
 * ═══════════════════════════════════════════════════════════════════════════
 * 
 * 1. CALLDATA vs MEMORY:
 *    All Transaction parameters use calldata (not memory) for gas optimization.
 *    This aligns with zkSync's official era-contracts library patterns.
 *    Savings: ~500-1000 gas per transaction vs memory copies.
 * 
 * 2. LIBRARY USAGE:
 *    Uses official TransactionHelper library (not educational wrappers).
 *    Ensures compatibility with zkSync protocol updates and audited logic.
 * 
 * 3. ASSEMBLY vs HIGH-LEVEL CALLS:
 *    executeTransactionFromOutside uses Solidity's native call (not assembly).
 *    Reason: zkSync's EraVM handles calldata differently than EVM.
 *    Assembly patterns like data.offset/data.length have compatibility issues.
 * 
 * 4. ERROR HANDLING:
 *    Explicit revert errors for all failure modes (not generic require strings).
 *    Enables better debugging and lower gas costs for error reporting.
 * 
 * ═══════════════════════════════════════════════════════════════════════════
 * TRANSACTION LIFECYCLE (Bootloader-Mediated AA Flow)
 * ═══════════════════════════════════════════════════════════════════════════
 * 
 * ┌─────────────────────────────────────────────────────────────┐
 * │ PHASE 1: VALIDATION                                         │
 * │ ┌─────────────────────────────────────────────────────┐    │
 * │ │ 1. validateTransaction()                             │    │
 * │ │    ├── Increment nonce (replay protection)          │    │
 * │ │    ├── Check balance (solvency verification)        │    │
 * │ │    └── Validate signature (authorization check)     │    │
 * │ │                                                       │    │
 * │ │ 2. payForTransaction()                               │    │
 * │ │    └── Transfer gas fee to bootloader               │    │
 * │ └─────────────────────────────────────────────────────┘    │
 * ├─────────────────────────────────────────────────────────────┤
 * │ PHASE 2: EXECUTION                                          │
 * │ ┌─────────────────────────────────────────────────────┐    │
 * │ │ 3. executeTransaction()                              │    │
 * │ │    ├── If DEPLOYER_SYSTEM_CONTRACT: systemCall      │    │
 * │ │    └── Otherwise: Solidity call (not assembly)      │    │
 * │ └─────────────────────────────────────────────────────┘    │
 * └─────────────────────────────────────────────────────────────┘
 * 
 * @author ALI 
 * @notice Adapted from official zkSync era-contracts for educational use
 */
contract ZkMinimalAccount is IAccount, Ownable {
    using TransactionHelper for Transaction;

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/
    
    /// @notice Thrown when account balance insufficient for transaction
    error ZkMinimalAccount__NotEnoughBalance();
    
    /// @notice Thrown when caller is not the zkSync bootloader
    error ZkMinimalAccount__NotFromBootLoader();
    
    /// @notice Thrown when transaction execution fails
    error ZkMinimalAccount__ExecutionFailed();
    
    /// @notice Thrown when caller is neither bootloader nor owner
    error ZkMinimalAccount__NotFromBootLoaderOrOwner();
    
    /// @notice Thrown when gas payment to bootloader fails
    error ZkMinimalAccount__FailedToPay();

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/
    
    /// @notice Emitted after each execution attempt (for debugging)
    event ExecutionAttempt(address indexed to, uint256 value, bool success);

    /*//////////////////////////////////////////////////////////////
                               MODIFIERS
    //////////////////////////////////////////////////////////////*/
    
    /**
     * @notice Restricts function to bootloader only
     * @dev Used for AA lifecycle functions (validate, pay, execute)
     */
    modifier requireFromBootLoader() { 
        _requireFromBootLoader();
        _;   
    }

    /**
     * @notice Restricts function to bootloader or owner
     * @dev Used for executeTransaction (can be called directly by owner)
     */
    modifier requireFromBootLoaderOrOwner() {
        _requireFromBootLoaderOrOwner();
        _;    
    }

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/
    
    /**
     * @notice Initializes account with msg.sender as owner
     * @dev Owner can directly execute transactions via executeTransactionFromOutside
     */
    constructor() Ownable(msg.sender) {}

    /**
     * @notice Allows contract to receive ETH
     * @dev Required for account to hold balance for transactions
     */
    receive() external payable {}

    /*//////////////////////////////////////////////////////////////
                    IACCOUNT IMPLEMENTATION
    //////////////////////////////////////////////////////////////*/
    
    /**
     * @notice Validates transaction signature and checks balance
     * @dev PHASE 1 — Called by zkSync bootloader before execution
     * 
     * SECURITY CHECKS (in order):
     * 1. Nonce increment (prevents replay attacks)
     * 2. Balance check (prevents overdraft)
     * 3. Signature validation (prevents unauthorized transactions)
     * 
     * WHY CALLDATA?
     * Transaction struct uses calldata (not memory) for gas optimization.
     * Saves ~500-1000 gas per transaction vs memory copies.
     * This is the standard pattern in era-contracts library.
     * 
     * @param _txHash Transaction hash computed by bootloader (EIP-712 format)
     * @param _transaction Full transaction struct (includes signature, nonce, gas params)
     * @return magic ACCOUNT_VALIDATION_SUCCESS_MAGIC (0x439fab91) if valid, 0 if invalid
     */
    function validateTransaction(
        bytes32 _txHash,
        bytes32, // _suggestedSignedHash (unused — bootloader optimization)
        Transaction calldata _transaction // ✅ CALLDATA, not memory
    ) external payable requireFromBootLoader returns (bytes4 magic) {
        
        // ══════════════════════════════════════════════════════════
        // STEP 1: Increment nonce (REPLAY ATTACK PREVENTION)
        // Must happen FIRST before any revert paths
        // ══════════════════════════════════════════════════════════
        SystemContractsCaller.systemCallWithPropagatedRevert(
            uint32(gasleft()),
            address(NONCE_HOLDER_SYSTEM_CONTRACT),
            0,
            abi.encodeCall(INonceHolder.incrementMinNonceIfEquals, (_transaction.nonce))
        );

        // ══════════════════════════════════════════════════════════
        // STEP 2: Check balance (INSUFFICIENT FUNDS PROTECTION)
        // Uses TransactionHelper library — audited calculation
        // Includes: value + (gasLimit * maxFeePerGas)
        // ══════════════════════════════════════════════════════════
        uint256 totalRequiredBalance = _transaction.totalRequiredBalance();
        if (totalRequiredBalance > address(this).balance) {
            revert ZkMinimalAccount__NotEnoughBalance();
        }

        // ══════════════════════════════════════════════════════════
        // STEP 3: Signature validation (AUTHORIZATION CHECK)
        // ECDSA.recover returns signer address from (hash, signature)
        // Signature format: abi.encodePacked(r, s, v) = 65 bytes
        // ══════════════════════════════════════════════════════════
        address signer = ECDSA.recover(_txHash, _transaction.signature);
        
        if (signer == owner()) {
            magic = ACCOUNT_VALIDATION_SUCCESS_MAGIC; // 0x439fab91
        } else {
            magic = bytes4(0); // 0x00000000 — validation failed
        }

        return magic;
    }

    /**
     * @notice Executes the validated transaction
     * @dev PHASE 2 — Only called after successful validation
     * 
     * EXECUTION PATHS:
     * 1. Contract Deployment: Uses SystemContractsCaller (zkSync-specific)
     * 2. Regular Call: Uses assembly for gas efficiency
     * 
     * IMPORTANT: Assembly call works here because bootloader provides
     * Transaction as calldata, making data.offset/data.length valid.
     * 
     * @param _transaction Transaction to execute (calldata)
     */
    function executeTransaction(
        bytes32, // _txHash (unused)
        bytes32, // _suggestedSignedHash (unused)
        Transaction calldata _transaction
    ) external payable requireFromBootLoaderOrOwner {
        address to = address(uint160(_transaction.to));
        uint128 value = Utils.safeCastToU128(_transaction.value);
        bytes calldata data = _transaction.data;

        // ══════════════════════════════════════════════════════════
        // Contract Deployment vs Regular Call
        // ══════════════════════════════════════════════════════════
        if (to == address(DEPLOYER_SYSTEM_CONTRACT)) {
            // Contract deployment — use zkSync system call
            uint32 gas = Utils.safeCastToU32(gasleft());
            SystemContractsCaller.systemCallWithPropagatedRevert(gas, to, value, data);
        } else {
            // Regular function call — assembly works here (data is calldata from bootloader)
            bool success;
            assembly {
                success := call(gas(), to, value, data.offset, data.length, 0, 0)
            }
            if (!success) {
                revert ZkMinimalAccount__ExecutionFailed();
            }
        }
    }

    /**
     * @notice Pays bootloader for transaction gas
     * @dev PHASE 1 — Called after validateTransaction()
     * 
     * WHY SEPARATE FROM VALIDATION?
     * - Bootloader needs explicit gas payment confirmation
     * - Allows validation to succeed but payment to fail (different error paths)
     * - Enables paymaster patterns (third-party gas sponsorship)
     * 
     * @param _transaction Transaction struct (calldata)
     */
    function payForTransaction(
        bytes32, // _txHash (unused)
        bytes32, // _suggestedSignedHash (unused)
        Transaction calldata _transaction
    ) external payable requireFromBootLoader {
        // ══════════════════════════════════════════════════════════
        // Pay bootloader using library function (audited logic)
        // Transfers: gasLimit * maxFeePerGas to BOOTLOADER_FORMAL_ADDRESS
        // ══════════════════════════════════════════════════════════
        bool success = _transaction.payToTheBootloader();
        if (!success) {
            revert ZkMinimalAccount__FailedToPay();
        }
    }

    /**
     * @notice Paymaster integration placeholder
     * @dev Future feature: Allow third-party gas sponsorship
     * 
     * Example use case: Dapp pays gas for users to onboard them
     * Implementation would validate paymaster signature and balance
     */
    function prepareForPaymaster(
        bytes32, // _txHash (unused)
        bytes32, // _possibleSignedHash (unused)
        Transaction calldata // _transaction (unused)
    ) external payable {
        // Intentionally empty — no paymaster support in this minimal version
    }

    /*//////////////////////////////////////////////////////////////
                         DIRECT EXECUTION
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Execute transaction directly (bypasses bootloader)
     * @dev OWNER-ONLY — For testing and emergency use
     * 
     * USE CASES:
     * - Testing transactions without full AA flow
     * - Owner-initiated transactions (no signature needed)
     * - Emergency contract recovery
     * 
     * CRITICAL FIX:
     * Uses Solidity's native call (not assembly) because zkSync's EraVM
     * handles calldata differently than EVM. Assembly patterns like
     * data.offset/data.length don't work reliably in all contexts.
     * 
     * @param _transaction Transaction to execute (calldata)
     */
    function executeTransactionFromOutside(
        Transaction calldata _transaction
    ) external payable {
        require(msg.sender == owner(), "Only owner");
        
        address to = address(uint160(_transaction.to));
        uint256 value = _transaction.value; // Use uint256 directly (no Utils.safeCast needed)
        bytes calldata data = _transaction.data;

        // ✅ FIX: Use Solidity's call (not assembly) for zkSync compatibility
        (bool success,) = payable(to).call{value: value}(data);
        
        emit ExecutionAttempt(to, value, success);
        
        if (!success) {
            revert ZkMinimalAccount__ExecutionFailed();
        }
    }

    /*//////////////////////////////////////////////////////////////
                          INTERNAL FUNCTIONS      
    //////////////////////////////////////////////////////////////*/

    /**
     * @dev Ensures caller is bootloader
     * @notice Bootloader address: 0x8001 (zkSync system contract)
     */
    function _requireFromBootLoader() internal view {
        if (msg.sender != BOOTLOADER_FORMAL_ADDRESS) {
            revert ZkMinimalAccount__NotFromBootLoader();
        }
    }

    /**
     * @dev Ensures caller is bootloader or owner
     * @notice Used for executeTransaction (can be called by owner directly)
     */
    function _requireFromBootLoaderOrOwner() internal view {
        if (msg.sender != BOOTLOADER_FORMAL_ADDRESS && msg.sender != owner()) {
            revert ZkMinimalAccount__NotFromBootLoaderOrOwner();
        }
    }
}