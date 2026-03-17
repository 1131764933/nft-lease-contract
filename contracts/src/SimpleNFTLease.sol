// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

/**
 * @title SimpleNFTLease
 * @dev 最小版 NFT 租赁合约
 * 
 * 核心功能：
 * 1. borrow() - 租入NFT
 * 2. returnNFT() - 退还NFT
 * 3. withdrawRent() - 提取租金
 */
contract SimpleNFTLease is IERC721Receiver {

    // ============ 事件 ============
    event Borrowed(address indexed taker, address indexed maker, bytes32 orderHash, uint256 collateral);
    event Returned(address indexed taker, bytes32 orderHash, uint256 refund);
    event RentWithdrawn(address indexed maker, uint256 amount);

    // ============ 错误 ============
    error InsufficientPayment();
    error NotNFTOwner();
    error NotRenter();
    error OrderNotFound();

    // ============ 数据结构 ============
    
    /// @notice 出租订单
    struct RentoutOrder {
        address maker;       // 出租人
        address nftCa;      // NFT合约地址
        uint256 tokenId;    // NFT ID
        uint256 dailyRent;  // 每日租金 (wei)
        uint256 maxDays;    // 最大租赁天数
    }

    /// @notice 租赁订单
    struct BorrowOrder {
        address taker;       // 租客
        uint256 collateral; // 抵押金
        uint256 startTime;  // 开始时间
        uint256 rentPaid;   // 已付租金
        RentoutOrder info;  // 出租订单
    }

    // ============ 存储 ============
    
    /// @notice orderHash => 租赁订单
    mapping(bytes32 => BorrowOrder) public orders;
    
    /// @notice maker => 可提取租金
    mapping(address => uint256) public pendingRent;
    
    /// @notice NFT是否在托管
    mapping(address => mapping(uint256 => bool)) public nftEscrow;

    // ============ 核心功能 ============

    /**
     * @notice 租入NFT
     * @dev 最简版：直接给定订单参数，不需要签名
     */
    function borrow(
        address maker,
        address nftCa,
        uint256 tokenId,
        uint256 dailyRent,
        uint256 maxDays,
        uint256 rentalDays
    ) external payable {
        // 1. 检查支付
        uint256 rent = dailyRent * rentalDays;
        uint256 collateral = msg.value - rent;
        
        if (msg.value < rent) {
            revert InsufficientPayment();
        }
        
        // 2. 检查NFT是否已在托管
        if (!nftEscrow[nftCa][tokenId]) {
            IERC721 nft = IERC721(nftCa);
            
            // 检查maker是否是NFT owner
            if (nft.ownerOf(tokenId) != maker) {
                revert NotNFTOwner();
            }
            
            // 从maker转到合约托管
            nft.safeTransferFrom(maker, address(this), tokenId);
            nftEscrow[nftCa][tokenId] = true;
        }
        
        // 3. 生成订单哈希
        bytes32 orderHash = keccak256(abi.encode(
            maker, nftCa, tokenId, dailyRent, maxDays, block.timestamp
        ));
        
        // 4. 创建订单
        orders[orderHash] = BorrowOrder({
            taker: msg.sender,
            collateral: collateral,
            startTime: block.timestamp,
            rentPaid: rent,
            info: RentoutOrder({
                maker: maker,
                nftCa: nftCa,
                tokenId: tokenId,
                dailyRent: dailyRent,
                maxDays: maxDays
            })
        });
        
        // 5. 记录租金（待提取）
        pendingRent[maker] += rent;
        
        // 6. 如果多付，退还
        if (msg.value > rent + collateral) {
            payable(msg.sender).transfer(msg.value - rent - collateral);
        }
        
        emit Borrowed(msg.sender, maker, orderHash, collateral);
    }

    /**
     * @notice 退还NFT
     */
    function returnNFT(bytes32 orderHash) external {
        BorrowOrder storage order = orders[orderHash];
        
        // 1. 检查订单存在
        if (order.taker == address(0)) {
            revert OrderNotFound();
        }
        
        // 2. 检查是租客调用
        if (msg.sender != order.taker) {
            revert NotRenter();
        }
        
        // 3. 计算实际使用天数
        uint256 daysUsed = (block.timestamp - order.startTime) / 86400; // 86400 = 1天
        if (daysUsed == 0) daysUsed = 1; // 最少1天
        
        // 4. 计算实际租金
        uint256 actualRent = order.info.dailyRent * daysUsed;
        
        // 5. 计算退款 (抵押 + 多付的租金 - 实际租金)
        uint256 refund = order.collateral + order.rentPaid - actualRent;
        
        // 6. NFT 退回给 maker
        nftEscrow[order.info.nftCa][order.info.tokenId] = false;
        IERC721(order.info.nftCa).safeTransferFrom(
            address(this),
            order.info.maker,
            order.info.tokenId
        );
        
        // 7. 退款给 taker
        if (refund > 0) {
            payable(msg.sender).transfer(refund);
        }
        
        // 8. 删除订单
        delete orders[orderHash];
        
        emit Returned(msg.sender, orderHash, refund);
    }

    /**
     * @notice 提取租金
     */
    function withdrawRent() external {
        uint256 amount = pendingRent[msg.sender];
        
        if (amount > 0) {
            pendingRent[msg.sender] = 0;
            payable(msg.sender).transfer(amount);
            
            emit RentWithdrawn(msg.sender, amount);
        }
    }

    // ============ 辅助函数 ============

    /// @notice 接收NFT
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    /// @notice 接收ETH
    receive() external payable {}
}
