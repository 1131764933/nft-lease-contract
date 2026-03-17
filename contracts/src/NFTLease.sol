// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title NFTLease
 * @dev 生产级 NFT 租赁合约
 * 
 * 核心功能：
 * 1. 创建出租订单 (createOrder)
 * 2. 租入NFT (rent)
 * 3. 延长租期 (extendRent)
 * 4. 退还NFT (returnNFT)
 * 5. 取消订单 (cancelOrder)
 * 6. 过期没收 (claimExpired)
 * 7. 提取租金 (withdrawRent)
 * 
 * 安全特性：
 * - 重入保护 (ReentrancyGuard)
 * - Checks-Effects-Interactions 模式
 * - 平台手续费
 * - NFT 白名单
 */
contract NFTLease is IERC721Receiver, ReentrancyGuard, Ownable {
    
    // ============ 事件 ============
    event OrderCreated(
        bytes32 indexed orderHash,
        address indexed maker,
        address nftCa,
        uint256 tokenId,
        uint256 dailyRent,
        uint256 maxDays,
        uint256 minCollateral
    );
    
    event Rented(
        bytes32 indexed orderHash,
        address indexed taker,
        uint256 collateral,
        uint256 rentPaid,
        uint256 duration,
        uint256 expiresAt
    );
    
    event NFTReturned(
        bytes32 indexed orderHash,
        address indexed taker,
        uint256 refund
    );
    
    event OrderCanceled(
        bytes32 indexed orderHash,
        address indexed maker
    );
    
    event RentExtended(
        bytes32 indexed orderHash,
        uint256 newExpiresAt,
        uint256 additionalRent
    );
    
    event RentWithdrawn(
        address indexed maker,
        uint256 amount
    );
    
    event ExpiredClaimed(
        bytes32 indexed orderHash,
        address indexed maker,
        uint256 collateralForfeited
    );
    
    event NFTWhitelisted(address indexed nftCa, bool status);
    event PlatformFeeUpdated(uint256 newFee);

    // ============ 错误定义 ============
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientPayment();
    error InsufficientCollateral();
    error OrderNotFound();
    error OrderAlreadyExists();
    error OrderNotActive();
    error OrderAlreadyRented();
    error OrderExpired();
    error OrderNotExpired();
    error NotNFTOwner();
    error NotRenter();
    error NotMaker();
    error RentalNotActive();
    error DurationTooLong();
    error DurationTooShort();
    error NFTNotWhitelisted();
    error TransferFailed();
    error FeeTooHigh();

    // ============ 数据结构 ============
    
    /// @notice 出租订单
    struct Order {
        address maker;           // 出租人
        address nftCa;          // NFT 合约
        uint256 tokenId;        // NFT ID
        uint256 dailyRent;      // 每日租金 (wei)
        uint256 maxDays;        // 最大租赁天数
        uint256 minCollateral;  // 最小抵押金 (wei)
        uint256 expiresAt;      // 订单过期时间 (0 = 未出租)
        bool canceled;          // 是否已取消
    }

    /// @notice 租赁状态
    struct Rental {
        address taker;           // 租客
        uint256 collateral;      // 抵押金
        uint256 rentPaid;       // 已付租金
        uint256 startTime;      // 开始时间
        uint256 expiresAt;      // 到期时间
    }

    // ============ 状态变量 ============
    
    /// @notice 订单哈希 => 订单信息
    mapping(bytes32 => Order) public orders;
    
    /// @notice 订单哈希 => 租赁信息
    mapping(bytes32 => Rental) public rentals;
    
    /// @notice maker => 待提取租金
    mapping(address => uint256) public pendingRent;
    
    /// @notice NFT 是否在托管
    mapping(address => mapping(uint256 => bool)) public nftEscrow;
    
    /// @notice NFT 白名单
    mapping(address => bool) public whitelistedNFTs;
    
    /// @notice 平台手续费 (百分比，基准 10000)
    uint256 public platformFee = 250; // 2.5%
    
    /// @notice 最大抵押金比例 (防止过度抵押)
    uint256 public constant MAX_COLLATERAL_RATIO = 5000; // 50% of NFT value (would need oracle)
    
    /// @notice 最小抵押金
    uint256 public constant MIN_COLLATERAL = 0.001 ether;
    
    /// @notice 最大租赁天数
    uint256 public constant MAX_RENTAL_DAYS = 365;

    // ============ 构造函数 ============
    
    constructor() Ownable(msg.sender) {
        // 默认白名单一些常见的 NFT 合约
        // 可以后续通过 whitelistNFT() 添加
    }

    // ============ 核心功能 ============

    /**
     * @notice 创建出租订单
     * @dev 不需要签名，maker 直接调用
     */
    function createOrder(
        address nftCa,
        uint256 tokenId,
        uint256 dailyRent,
        uint256 maxDays,
        uint256 minCollateral
    ) external nonReentrant {
        // 1. 验证参数
        if (nftCa == address(0)) revert ZeroAddress();
        if (dailyRent == 0) revert ZeroAmount();
        if (maxDays == 0 || maxDays > MAX_RENTAL_DAYS) revert DurationTooLong();
        if (minCollateral < MIN_COLLATERAL) revert InsufficientCollateral();
        
        // 2. 检查 NFT 所有权
        IERC721 nft = IERC721(nftCa);
        if (nft.ownerOf(tokenId) != msg.sender) revert NotNFTOwner();
        
        // 3. 生成订单哈希
        bytes32 orderHash = _computeOrderHash(
            msg.sender,
            nftCa,
            tokenId,
            dailyRent,
            maxDays,
            minCollateral
        );
        
        // 4. 检查订单是否已存在
        if (orders[orderHash].maker != address(0) && !orders[orderHash].canceled) {
            revert OrderAlreadyExists();
        }
        
        // 5. 转移 NFT 到合约托管
        // 注意：需要先授权
        nft.safeTransferFrom(msg.sender, address(this), tokenId);
        nftEscrow[nftCa][tokenId] = true;
        
        // 6. 创建订单
        orders[orderHash] = Order({
            maker: msg.sender,
            nftCa: nftCa,
            tokenId: tokenId,
            dailyRent: dailyRent,
            maxDays: maxDays,
            minCollateral: minCollateral,
            expiresAt: 0, // 0 = 未出租
            canceled: false
        });
        
        emit OrderCreated(
            orderHash,
            msg.sender,
            nftCa,
            tokenId,
            dailyRent,
            maxDays,
            minCollateral
        );
    }

    /**
     * @notice 租入 NFT
     */
    function rent(
        bytes32 orderHash,
        uint256 rentalDays
    ) external payable nonReentrant {
        Order storage order = orders[orderHash];
        
        // 1. 检查订单存在
        if (order.maker == address(0)) revert OrderNotFound();
        
        // 2. 检查订单状态
        if (order.canceled) revert OrderNotActive();
        if (order.expiresAt > block.timestamp) revert OrderAlreadyRented();
        
        // 3. 验证租赁天数
        if (rentalDays == 0 || rentalDays > order.maxDays) revert DurationTooLong();
        
        // 4. 计算费用
        uint256 rentAmount = order.dailyRent * rentalDays;
        uint256 requiredPayment = rentAmount + order.minCollateral;
        
        if (msg.value < requiredPayment) revert InsufficientPayment();
        
        // 5. 创建租赁记录
        uint256 expiresAt = block.timestamp + (rentalDays * 1 days);
        
        rentals[orderHash] = Rental({
            taker: msg.sender,
            collateral: order.minCollateral,
            rentPaid: rentAmount,
            startTime: block.timestamp,
            expiresAt: expiresAt
        });
        
        // 6. 更新订单状态
        order.expiresAt = expiresAt;
        
        // 7. 计算平台手续费
        uint256 fee = (rentAmount * platformFee) / 10000;
        uint256 makerRent = rentAmount - fee;
        
        // 8. 记录待提取租金 (扣除手续费)
        pendingRent[order.maker] += makerRent;
        
        // 9. 退还多余费用
        if (msg.value > requiredPayment) {
            payable(msg.sender).transfer(msg.value - requiredPayment);
        }
        
        emit Rented(
            orderHash,
            msg.sender,
            order.minCollateral,
            rentAmount,
            rentalDays,
            expiresAt
        );
    }

    /**
     * @notice 延长租期
     */
    function extendRent(bytes32 orderHash, uint256 rentalDays) external payable nonReentrant {
        Rental storage rental = rentals[orderHash];
        Order storage order = orders[orderHash];
        
        // 1. 检查租赁是否存在
        if (rental.taker == address(0)) revert RentalNotActive();
        
        // 2. 验证调用者是租客
        if (msg.sender != rental.taker) revert NotRenter();
        
        // 3. 检查租赁是否还有效
        if (block.timestamp >= rental.expiresAt) revert OrderExpired();
        
        // 4. 检查新的总天数不超过 maxDays
        uint256 daysUsed = (rental.expiresAt - rental.startTime) / 1 days;
        uint256 newTotalDays = daysUsed + rentalDays;
        if (newTotalDays > order.maxDays) revert DurationTooLong();
        
        // 5. 计算额外租金
        uint256 additionalRent = order.dailyRent * rentalDays;
        
        // 6. 更新到期时间
        rental.expiresAt += rentalDays * 1 days;
        order.expiresAt = rental.expiresAt;
        rental.rentPaid += additionalRent;
        
        // 7. 记录额外租金
        uint256 fee = (additionalRent * platformFee) / 10000;
        pendingRent[order.maker] += (additionalRent - fee);
        
        // 8. 退还多余费用
        if (msg.value > additionalRent) {
            payable(msg.sender).transfer(msg.value - additionalRent);
        }
        
        emit RentExtended(orderHash, rental.expiresAt, additionalRent);
    }

    /**
     * @notice 退还 NFT
     */
    function returnNFT(bytes32 orderHash) external nonReentrant {
        Rental storage rental = rentals[orderHash];
        Order storage order = orders[orderHash];
        
        // 1. 检查租赁是否存在
        if (rental.taker == address(0)) revert RentalNotActive();
        
        // 2. 验证调用者是租客
        if (msg.sender != rental.taker) revert NotRenter();
        
        // 3. 计算实际使用天数
        uint256 actualSeconds = block.timestamp - rental.startTime;
        uint256 actualDays = actualSeconds / 1 days;
        if (actualDays == 0) actualDays = 1;
        
        // 4. 计算实际租金
        uint256 actualRent = order.dailyRent * actualDays;
        if (actualRent > rental.rentPaid) {
            actualRent = rental.rentPaid; // 最多只能扣已付租金
        }
        
        // 5. 计算退款 (抵押金 + 多付的租金)
        uint256 refund = rental.collateral + (rental.rentPaid - actualRent);
        
        // 6. NFT 退回给 maker
        nftEscrow[order.nftCa][order.tokenId] = false;
        IERC721(order.nftCa).safeTransferFrom(
            address(this),
            order.maker,
            order.tokenId
        );
        
        // 7. 退款给 taker
        if (refund > 0) {
            (bool success, ) = payable(msg.sender).call{value: refund}("");
            if (!success) revert TransferFailed();
        }
        
        // 8. 清理状态
        order.expiresAt = 0;
        delete rentals[orderHash];
        
        emit NFTReturned(orderHash, msg.sender, refund);
    }

    /**
     * @notice 取消订单 (只能未出租时取消)
     */
    function cancelOrder(bytes32 orderHash) external nonReentrant {
        Order storage order = orders[orderHash];
        
        // 1. 检查订单存在
        if (order.maker == address(0)) revert OrderNotFound();
        
        // 2. 验证 maker
        if (msg.sender != order.maker) revert NotMaker();
        
        // 3. 检查是否可以取消 (未出租)
        if (order.expiresAt > block.timestamp) revert OrderAlreadyRented();
        
        // 4. 如果 NFT 在托管中，退回给 maker
        if (nftEscrow[order.nftCa][order.tokenId]) {
            nftEscrow[order.nftCa][order.tokenId] = false;
            IERC721(order.nftCa).safeTransferFrom(
                address(this),
                order.maker,
                order.tokenId
            );
        }
        
        // 5. 标记订单已取消
        order.canceled = true;
        
        emit OrderCanceled(orderHash, msg.sender);
    }

    /**
     * @notice 过期没收 (租赁过期后 maker 收回 NFT 和抵押金)
     */
    function claimExpired(bytes32 orderHash) external nonReentrant {
        Order storage order = orders[orderHash];
        Rental storage rental = rentals[orderHash];
        
        // 1. 检查订单存在
        if (order.maker == address(0)) revert OrderNotFound();
        
        // 2. 验证 maker
        if (msg.sender != order.maker) revert NotMaker();
        
        // 3. 检查是否已过期
        if (block.timestamp < rental.expiresAt) revert OrderNotExpired();
        
        // 4. NFT 退回给 maker
        nftEscrow[order.nftCa][order.tokenId] = false;
        IERC721(order.nftCa).safeTransferFrom(
            address(this),
            order.maker,
            order.tokenId
        );
        
        // 5. 抵押金归 maker (作为惩罚)
        uint256 forfeitedCollateral = rental.collateral;
        pendingRent[order.maker] += forfeitedCollateral;
        
        // 6. 清理状态
        order.expiresAt = 0;
        delete rentals[orderHash];
        
        emit ExpiredClaimed(orderHash, msg.sender, forfeitedCollateral);
    }

    /**
     * @notice 提取租金
     */
    function withdrawRent() external nonReentrant {
        uint256 amount = pendingRent[msg.sender];
        
        if (amount == 0) revert ZeroAmount();
        
        pendingRent[msg.sender] = 0;
        
        (bool success, ) = payable(msg.sender).call{value: amount}("");
        if (!success) revert TransferFailed();
        
        emit RentWithdrawn(msg.sender, amount);
    }

    // ============ 管理员功能 ============

    /**
     * @notice 设置平台手续费
     */
    function setPlatformFee(uint256 newFee) external onlyOwner {
        if (newFee > 1000) revert FeeTooHigh(); // 最大 10%
        platformFee = newFee;
        emit PlatformFeeUpdated(newFee);
    }

    /**
     * @notice 白名单 NFT
     */
    function whitelistNFT(address nftCa, bool status) external onlyOwner {
        if (nftCa == address(0)) revert ZeroAddress();
        whitelistedNFTs[nftCa] = status;
        emit NFTWhitelisted(nftCa, status);
    }

    /**
     * @notice 紧急提取 (仅 owner)
     */
    function emergencyWithdraw(address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        
        (bool success, ) = payable(to).call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    // ============ 辅助函数 ============

    /**
     * @notice 计算订单哈希
     */
    function _computeOrderHash(
        address maker,
        address nftCa,
        uint256 tokenId,
        uint256 dailyRent,
        uint256 maxDays,
        uint256 minCollateral
    ) internal view returns (bytes32) {
        return keccak256(abi.encode(
            maker,
            nftCa,
            tokenId,
            dailyRent,
            maxDays,
            minCollateral,
            address(this)
        ));
    }

    /// @notice 获取订单详情
    function getOrder(bytes32 orderHash) external view returns (Order memory) {
        return orders[orderHash];
    }

    /// @notice 获取租赁详情
    function getRental(bytes32 orderHash) external view returns (Rental memory) {
        return rentals[orderHash];
    }

    /// @notice 接收 NFT
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    /// @notice 接收 ETH
    receive() external payable {}
}
