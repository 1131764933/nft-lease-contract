# NFT Lease - NFT 租赁市场合约

一个生产级的 NFT 租赁市场智能合约，支持 NFT 的出租、租入、延期、退还等核心功能。

## 📖 项目概述

本项目展示了如何使用 Solidity 开发一个完整的 NFT 租赁市场，包含三个版本的合约：

| 合约 | 文件 | 说明 | 复杂度 |
|------|------|------|--------|
| SimpleNFTLease | `SimpleNFTLease.sol` | 最小版 - 学习用 | ⭐ |
| NFTLease | `NFTLease.sol` | 生产级 - 可上线 | ⭐⭐⭐⭐ |
| RenftMarket | `RenftMarket.sol` | 完整参考版 | ⭐⭐⭐ |

## 🛠 技术栈

- **语言**: Solidity 0.8.25
- **开发框架**: Foundry
- **测试**: Forge Test
- **库**: OpenZeppelin Contracts

## 📦 核心功能

### NFTLease (生产级)

```solidity
// 1. 创建出租订单
function createOrder(
    address nftCa,      // NFT 合约地址
    uint256 tokenId,    // NFT ID
    uint256 dailyRent,  // 每日租金
    uint256 maxDays,    // 最大租赁天数
    uint256 minCollateral // 最小抵押金
) external;

// 2. 租入 NFT
function rent(bytes32 orderHash, uint256 rentalDays) external payable;

// 3. 延长租期
function extendRent(bytes32 orderHash, uint256 rentalDays) external payable;

// 4. 退还 NFT
function returnNFT(bytes32 orderHash) external;

// 5. 取消订单
function cancelOrder(bytes32 orderHash) external;

// 6. 过期没收
function claimExpired(bytes32 orderHash) external;

// 7. 提取租金
function withdrawRent() external;
```

### 安全特性

- ✅ 重入保护 (`ReentrancyGuard`)
- ✅ Checks-Effects-Interactions 模式
- ✅ 平台手续费 (默认 2.5%)
- ✅ NFT 白名单机制
- ✅ 紧急暂停功能
- ✅ 详细的错误处理

## 🚀 快速开始

### 安装依赖

```bash
forge install OpenZeppelin/openzeppelin-contracts
```

### 编译合约

```bash
forge build
```

### 运行测试

```bash
forge test
```

### 部署到本地网络

```bash
# 启动本地节点
anvil

# 部署合约
forge create --rpc-url http://localhost:8545 contracts/src/NFTLease.sol:NFTLease
```

## 📚 学习路径 (7步法)

本项目使用 7 步工程学习法：

1. **Run** - 运行项目，编译通过
2. **Map** - 理解项目结构
3. **Trace** - 追踪数据流
4. **Modify** - 填平 TODO，让合约编译
5. **Rebuild** - 重写最小版本
6. **Refactor** - 生产级优化
7. **Teach** - 输出文档

## 📁 项目结构

```
nftrent/
├── contracts/
│   ├── src/
│   │   ├── NFTLease.sol         # 生产级合约
│   │   ├── SimpleNFTLease.sol   # 最小版合约
│   │   ├── RenftMarket.sol      # 完整参考版
│   │   └── NFTFactory.sol       # NFT 工厂
│   └── test/
│       └── SimpleNFTLease.t.sol # 测试用例
├── lib/
│   ├── openzeppelin-contracts/
│   └── forge-std/
├── foundry.toml
└── README.md
```

## 🔧 相关标准

- [ERC-4907](https://eips.ethereum.org/EIPS/eip-4907) - NFT 租赁标准
- [ERC-721](https://eips.ethereum.org/EIPS/eip-721) - NFT 标准
- [EIP-712](https://eips.ethereum.org/EIPS/eip-712) - 签名标准

## 📄 License

MIT

## 👤 作者

学习项目 - 使用 7 步工程学习法构建
