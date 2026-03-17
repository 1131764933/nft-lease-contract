// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/**
 * @title RenftMarket
 * @dev NFT租赁市场合约
 * 
 * 功能：
 * 1. 出租NFT - maker 设置租金、抵押金、最大租赁时长
 * 2. 租入NFT - taker 支付抵押+租金，获得NFT使用权
 * 3. 退还NFT - taker 可随时退还，按天计算租金
 * 4. 提取租金 - maker 可提取已赚取的租金
 * 5. 过期处理 - 租赁过期后自动收回
 */
contract RenftMarket is EIP712, IERC721Receiver {
    
    // ============ 事件 ============
    event BorrowNFT(
        address indexed taker, 
        address indexed maker, 
        bytes32 orderHash, 
        uint256 collateral,
        uint256 rentPaid,
        uint256 duration
    );
    
    event OrderCanceled(address indexed maker, bytes32 orderHash);
    
    event NFTReturned(
        address indexed taker, 
        bytes32 orderHash,
        uint256 refund,
        uint256 rentPaid
    );
    
    event RentWithdrawn(
        address indexed maker, 
        uint256 amount
    );
    
    event NFTDeposited(
        address indexed maker, 
        address indexed nftCa,
        uint256 tokenId,
        bytes32 orderHash
    );

    // ============ 错误定义 ============
    error InvalidSignature();
    error OrderAlreadyCanceled();
    error OrderNotFound();
    error OrderExpired();
    error OrderAlreadyRented();
    error InsufficientPayment();
    error NotNFTOwner();
    error NotRenter();
    error RentalNotExpired();
    error TransferFailed();

    // ============ 数据结构 ============
    
    /// @notice 出租订单
    struct RentoutOrder {
        address maker;           // 出租方地址
        address nft_ca;          // NFT合约地址
        uint256 token_id;        // NFT tokenId
        uint256 daily_rent;     // 每日租金 (wei)
        uint256 max_rental_duration; // 最大租赁时长 (秒)
        uint256 min_collateral; // 最小抵押金 (wei)
        uint256 list_endtime;   // 挂单结束时间 (Unix timestamp)
    }

    /// @notice 租赁订单
    struct BorrowOrder {
        address taker;           // 租方人地址
        uint256 collateral;      // 实际支付的抵押金
        uint256 start_time;      // 租赁开始时间
        uint256 rental_duration; // 租赁时长（秒）
        RentoutOrder rentinfo;  // 出租订单详情
    }

    // ============ 存储 ============
    
    /// @notice 订单哈希 => 租赁订单
    mapping(bytes32 => BorrowOrder) public orders;
    
    /// @notice 订单哈希 => 是否已取消
    mapping(bytes32 => bool) public canceledOrders;
    
    /// @notice maker地址 => 可提取的租金
    mapping(address => uint256) public pendingRent;
    
    /// @notice NFT是否在市场中托管
    mapping(address => mapping(uint256 => bool)) public nftEscrow;

    // EIP712 类型哈希
    bytes32 constant RENTOUT_ORDER_TYPEHASH = keccak256(
        "RentoutOrder(address maker,address nft_ca,uint256 token_id,uint256 daily_rent,uint256 max_rental_duration,uint256 min_collateral,uint256 list_endtime)"
    );

    constructor() EIP712("RenftMarket", "1") { }

    // ============ 核心函数 ============

    /**
     * @notice 计算订单哈希
     * @dev 使用 EIP712 标准进行哈希
     */
    function orderHash(RentoutOrder calldata order) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(
            RENTOUT_ORDER_TYPEHASH,
            order.maker,
            order.nft_ca,
            order.token_id,
            order.daily_rent,
            order.max_rental_duration,
            order.min_collateral,
            order.list_endtime
        )));
    }

    /**
     * @notice 取消订单
     * @dev 只能在订单未被租赁时取消
     */
    function cancelOrder(RentoutOrder calldata order) external {
        bytes32 hash = orderHash(order);
        
        // 验证调用者是 maker
        if (msg.sender != order.maker) {
            revert NotNFTOwner();
        }
        
        // 检查订单是否已取消
        if (canceledOrders[hash]) {
            revert OrderAlreadyCanceled();
        }
        
        // 如果NFT在托管中，需要取出
        if (nftEscrow[order.nft_ca][order.token_id]) {
            nftEscrow[order.nft_ca][order.token_id] = false;
            IERC721(order.nft_ca).safeTransferFrom(
                address(this), 
                order.maker, 
                order.token_id
            );
        }
        
        // 标记为已取消
        canceledOrders[hash] = true;
        
        emit OrderCanceled(order.maker, hash);
    }

    /**
     * @notice 租赁NFT
     * @dev 验证签名后，将NFT从出租人转移到租户，并存储订单信息
     */
    function borrow(
        RentoutOrder calldata order, 
        bytes calldata makerSignature,
        uint256 rentalDuration
    ) external payable {
        bytes32 hash = orderHash(order);
        
        // 1. 验证签名
        if (!_verifySignature(hash, makerSignature, order.maker)) {
            revert InvalidSignature();
        }
        
        // 2. 检查订单是否有效
        if (canceledOrders[hash]) {
            revert OrderAlreadyCanceled();
        }
        
        if (order.list_endtime > 0 && block.timestamp > order.list_endtime) {
            revert OrderExpired();
        }
        
        // 3. 检查租赁时长
        if (rentalDuration == 0 || rentalDuration > order.max_rental_duration) {
            revert RentalNotExpired(); // 借用错误类型，实际是时长无效
        }
        
        // 4. 计算费用
        uint256 totalRent = order.daily_rent * rentalDuration / 1 days;
        uint256 requiredPayment = order.min_collateral + totalRent;
        
        if (msg.value < requiredPayment) {
            revert InsufficientPayment();
        }
        
        // 5. 如果NFT不在托管中，从maker转账到合约
        if (!nftEscrow[order.nft_ca][order.token_id]) {
            // 先从maker转到合约（需要maker先授权）
            IERC721 nft = IERC721(order.nft_ca);
            
            // 检查maker是否是NFT owner
            if (nft.ownerOf(order.token_id) != order.maker) {
                revert NotNFTOwner();
            }
            
            // 从maker转移到合约
            nft.safeTransferFrom(order.maker, address(this), order.token_id);
            nftEscrow[order.nft_ca][order.token_id] = true;
            
            emit NFTDeposited(order.maker, order.nft_ca, order.token_id, hash);
        }
        
        // 6. 创建租赁订单
        orders[hash] = BorrowOrder({
            taker: msg.sender,
            collateral: msg.value - totalRent, // 扣除租金后剩余作为抵押
            start_time: block.timestamp,
            rental_duration: rentalDuration,
            rentinfo: order
        });
        
        // 7. 将租金放入待提取列表（而不是立即转给maker，防止重入）
        pendingRent[order.maker] += totalRent;
        
        // 8. 如果多付了，退还多余费用
        if (msg.value > requiredPayment) {
            payable(msg.sender).transfer(msg.value - requiredPayment);
        }
        
        emit BorrowNFT(
            msg.sender, 
            order.maker, 
            hash, 
            msg.value - totalRent,
            totalRent,
            rentalDuration
        );
    }

    /**
     * @notice 退还NFT
     * @dev 租户在租赁期内，可以随时退还NFT，根据租赁时长计算租金，剩余租金将会退还给出租人
     */
    function returnNFT(bytes32 orderHash) external {
        BorrowOrder storage order = orders[orderHash];
        
        // 1. 检查订单是否存在
        if (order.taker == address(0)) {
            revert OrderNotFound();
        }
        
        // 2. 验证调用者是租客
        if (msg.sender != order.taker) {
            revert NotRenter();
        }
        
        // 3. 计算实际租赁时长和租金
        uint256 actualDuration = block.timestamp - order.start_time;
        
        // 如果超过最大租赁时长，按最大时长计算
        if (actualDuration > order.rental_duration) {
            actualDuration = order.rental_duration;
        }
        
        // 计算实际租金（按秒计算，更精确）
        uint256 actualRent = order.rentinfo.daily_rent * actualDuration / 1 days;
        
        // 4. 计算退款
        uint256 refund = order.collateral + (order.rentinfo.daily_rent * order.rental_duration / 1 days) - actualRent;
        
        // 5. NFT 归还给 maker
        nftEscrow[order.rentinfo.nft_ca][order.rentinfo.token_id] = false;
        IERC721(order.rentinfo.nft_ca).safeTransferFrom(
            address(this),
            order.rentinfo.maker,
            order.rentinfo.token_id
        );
        
        // 6. 退还押金和剩余租金给 taker
        if (refund > 0) {
            payable(msg.sender).transfer(refund);
        }
        
        // 7. 删除订单
        delete orders[orderHash];
        
        emit NFTReturned(order.taker, orderHash, refund, actualRent);
    }

    /**
     * @notice 领取租金
     * @dev 出租人可以随时领取租金
     */
    function withdrawRent() external {
        uint256 amount = pendingRent[msg.sender];
        
        if (amount == 0) {
            revert TransferFailed(); // 没有可提取的租金
        }
        
        pendingRent[msg.sender] = 0;
        payable(msg.sender).transfer(amount);
        
        emit RentWithdrawn(msg.sender, amount);
    }

    /**
     * @notice 过期订单处理
     * @dev 租赁过期后，maker可以收回NFT和未提取的租金
     */
    function claimExpiredNFT(bytes32 orderHash) external {
        BorrowOrder storage order = orders[orderHash];
        
        if (order.taker == address(0)) {
            revert OrderNotFound();
        }
        
        // 检查租赁是否已过期
        uint256 expireTime = order.start_time + order.rental_duration;
        if (block.timestamp < expireTime) {
            revert RentalNotExpired(); // 借用错误类型
        }
        
        // 只有 maker 可以收回
        if (msg.sender != order.rentinfo.maker) {
            revert NotNFTOwner();
        }
        
        // NFT 归还给 maker
        nftEscrow[order.rentinfo.nft_ca][order.rentinfo.token_id] = false;
        IERC721(order.rentinfo.nft_ca).safeTransferFrom(
            address(this),
            order.rentinfo.maker,
            order.rentinfo.token_id
        );
        
        // 删除订单
        delete orders[orderHash];
        
        emit OrderCanceled(order.rentinfo.maker, orderHash);
    }

    // ============ 辅助函数 ============

    /**
     * @notice 验证EIP712签名
     */
    function _verifySignature(
        bytes32 hash, 
        bytes calldata signature, 
        address signer
    ) internal view returns (bool) {
        bytes32 digest = _hashTypedDataV4(hash);
        return ECDSA.recover(digest, signature) == signer;
    }

    /**
     * @notice 获取订单详情
     */
    function getOrder(bytes32 orderHash) external view returns (BorrowOrder memory) {
        return orders[orderHash];
    }

    /**
     * @notice 检查NFT是否在托管中
     */
    function isEscrow(address nftCa, uint256 tokenId) external view returns (bool) {
        return nftEscrow[nftCa][tokenId];
    }

    /**
     * @notice 接收NFT（实现IERC721Receiver）
     */
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    // ============ 接收ETH ============
    
    receive() external payable {}
}
