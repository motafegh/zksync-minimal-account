

# zkSync Minimal Account

[![zkSync](https://img.shields.io/badge/zkSync-Era-000000?logo=zkSync&logoColor=blue)](https://zksync.io/)
[![Foundry](https://img.shields.io/badge/Foundry-FFFFFF?logo=ethereum&logoColor=black)](https://getfoundry.sh/)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A production-ready, minimal zkSync Era native Account Abstraction implementation that follows the official protocol specifications and integrates directly with the zkSync bootloader system contracts.

## ✨ Features

- **Production-Grade Implementation**: Uses official `era-contracts` system interfaces (not educational wrappers)
- **Gas Optimized**: All transaction parameters use `calldata` instead of `memory` for significant gas savings (~500-1000 gas per tx)
- **Complete AA Lifecycle**:
  - Transaction validation with nonce management
  - Balance checks and gas payment handling
  - Secure execution paths for both regular calls and contract deployments
- **Owner Fallback**: Direct execution capability for testing and emergency scenarios
- **zkSync-EraVM Compatible**: Proper handling of EraVM-specific call patterns (avoids assembly pitfalls)
- **Secure by Design**:
  - Explicit revert errors for all failure modes
  - Proper replay protection via nonce increments
  - ECDSA signature validation

## 📦 Installation

```bash
forge install
```

This project depends on:
- [`matter-labs/era-contracts`](https://github.com/matter-labs/era-contracts) - Official zkSync system contracts
- [`OpenZeppelin/openzeppelin-contracts`](https://github.com/OpenZeppelin/openzeppelin-contracts) - Secure standard implementations
- [`foundry-rs/forge-std`](https://github.com/foundry-rs/forge-std) - Foundry testing utilities

## 🚀 Usage

### As a Smart Account
1. Deploy the contract with your EOA as the initial owner:
```solidity
ZkMinimalAccount account = new ZkMinimalAccount();
```

2. Fund the account with ETH for gas:
```bash
cast send <ACCOUNT_ADDRESS> --value 0.1ether
```

3. Submit transactions via zkSync's AA RPC endpoints using ECDSA signatures

### Owner Direct Execution
For testing and emergency scenarios, the owner can execute transactions directly:
```solidity
account.executeTransactionFromOutside(Transaction({
    txType: 0,
    from: owner,
    to: target,
    gasLimit: 300000,
    gasPerPubdataByteLimit: 1000,
    maxFeePerGas: 1000000000,
    maxPriorityFeePerGas: 100000000,
    paymaster: address(0),
    nonce: 0,
    value: 0,
    data: abi.encodeWithSignature("function()"),
    factoryDeps: new bytes[](0),
    signature: ""
}));
```

## 📜 Scripts

This repository includes a Foundry script for interacting with your AA account:

### `SendAATransaction.s.sol`
A production-ready script for creating and signing zkSync AA transactions with proper EIP-712 formatting.

#### Key Features:
- **Automatic nonce handling** via zkSync's NonceHolder system contract
- **Proper EIP-712 hash computation** matching zkSync's transaction format
- **Multiple execution modes**:
  - Default ETH transfer (`run()`)
  - Custom ETH transfers (`sendTo()`)
  - Contract interactions (`executeCall()`)
- **Detailed console logging** for debugging transaction parameters
- **Stack-safe design** that avoids stack-too-deep errors

#### Configuration:
Modify these constants at the top of the script:
```solidity
address constant ACCOUNT = 0x588758d8a0Ad1162A6294f3C274753137E664aE0; // Your AA account
address constant OWNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266; // Owner EOA
address constant RECIPIENT = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8; // Default recipient
uint256 constant OWNER_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80; // Private key (INSECURE - for testing only!)
```

⚠️ **SECURITY WARNING**: Never commit private keys to version control. This example uses a test key from Foundry's default accounts. For production use, load keys securely via environment variables.

#### Usage Examples:

1. **Default transaction** (sends 0.1 ETH to recipient):
```bash
forge script script/SendAATransaction.s.sol --fork-url http://localhost:8545 -vvv
```

2. **Custom ETH transfer**:
```bash
forge script script/SendAATransaction.s.sol:SendAATransaction --sig "sendTo(address,uint256)" 0xRecipientAddress 1000000000000000000 --fork-url http://localhost:8545 -vvv
```

3. **Contract interaction** (e.g., calling a swap function):
```bash
forge script script/SendAATransaction.s.sol:SendAATransaction --sig "executeCall(address,uint256,bytes)" 0xContractAddress 0 $(cast calldata "swap(uint256,uint256)" 100 200) --fork-url http://localhost:8545 -vvv
```

#### Transaction Flow:
```
1. Fetch current nonce from zkSync's NonceHolder system contract
2. Create transaction struct with proper zkSync formatting
3. Compute EIP-712 hash using domain separator and struct hash
4. Sign hash with owner's private key
5. Output signed transaction details for submission
```

## 🔧 Architecture

```
┌─────────────────────────────────────────────────────────────┐
│ PHASE 1: VALIDATION                                         │
│ ┌─────────────────────────────────────────────────────┐    │
│ │ 1. validateTransaction()                             │    │
│ │    ├── Increment nonce (replay protection)          │    │
│ │    ├── Check balance (solvency verification)        │    │
│ │    └── Validate signature (authorization check)     │    │
│ │                                                       │    │
│ │ 2. payForTransaction()                               │    │
│ │    └── Transfer gas fee to bootloader               │    │
│ └─────────────────────────────────────────────────────┘    │
├─────────────────────────────────────────────────────────────┤
│ PHASE 2: EXECUTION                                          │
│ ┌─────────────────────────────────────────────────────┐    │
│ │ 3. executeTransaction()                              │    │
│ │    ├── If DEPLOYER_SYSTEM_CONTRACT: systemCall      │    │
│ │    └── Otherwise: Optimized call execution          │    │
│ └─────────────────────────────────────────────────────┘    │
└─────────────────────────────────────────────────────────────┘
```

## ⚙️ Configuration

Configure your environment in `foundry.toml`:

```toml
[profile.default]
src = "src"
out = "zkout"
libs = ["lib"]
fs_permissions = [{ access = "read", path = "./"}]

# zkSync Era network settings
[rpc_endpoints]
era_testnet = "https://testnet.era.zksync.dev"
era_mainnet = "https://mainnet.era.zksync.io"
```

## 🧪 Testing

Run tests against zkSync Era local node:

```bash
# Start zkSync local node in another terminal
anvil-zksync

# Run tests
forge test --fork-url http://localhost:8545 -vvv
```

## 🔒 Security Considerations

- **Bootloader Protection**: All AA lifecycle functions are restricted to the zkSync bootloader (`0x8001`)
- **Replay Protection**: Nonce increments happen BEFORE any revert paths to prevent replay attacks
- **Balance Checks**: Strict validation before signature verification to prevent denial-of-service
- **Execution Safety**: Separate execution paths for system contracts vs regular calls
- **Error Handling**: Explicit, gas-efficient revert reasons for all failure scenarios
- **Script Security**: Example script uses test keys only - never commit production keys to source control

## 🚨 Important Notes for Production

1. **Key Management**: The example script contains test keys. For production:
   - Use environment variables (`vm.envUint("PRIVATE_KEY")`)
   - Consider hardware wallet integration
   - Implement multi-sig for critical operations

2. **Gas Parameters**: The script uses hardcoded gas values suitable for testnets. For mainnet:
   - Implement dynamic gas estimation
   - Consider gas price oracles
   - Add slippage controls for value transfers

3. **Nonce Handling**: The script fetches nonces from the system contract. In high-throughput scenarios:
   - Implement local nonce tracking with fallback to on-chain
   - Add retry logic for nonce conflicts

## 📜 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## 🙏 Acknowledgements

- Based on official [zkSync era-contracts](https://github.com/matter-labs/era-contracts)
- Uses [OpenZeppelin](https://openzeppelin.com/contracts/) secure implementations
- Built with [Foundry](https://github.com/foundry-rs/foundry)