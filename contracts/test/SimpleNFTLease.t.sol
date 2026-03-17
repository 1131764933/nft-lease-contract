// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import "forge-std/Test.sol";
import "../src/SimpleNFTLease.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";

// 测试用 NFT 合约
contract TestNFT is ERC721 {
    uint256 private _tokenId = 0;
    
    constructor() ERC721("TestNFT", "TNFT") {}
    
    function mint(address to) external {
        _mint(to, _tokenId);
        _tokenId++;
    }
    
    function burn(uint256 tokenId) external {
        _burn(tokenId);
    }
}

contract SimpleNFTLeaseTest is Test {
    SimpleNFTLease public lease;
    TestNFT public nft;
    
    address public maker = address(0x1);
    address public taker = address(0x2);
    
    uint256 public dailyRent = 0.1 ether;
    uint256 public collateral = 1 ether;
    
    function setUp() public {
        lease = new SimpleNFTLease();
        nft = new TestNFT();
        
        // 给 maker  mint 一个 NFT
        nft.mint(maker);
        
        // maker 授权 lease 合约可以转移 NFT
        vm.prank(maker);
        nft.setApprovalForAll(address(lease), true);
    }
    
    /// @notice 测试：成功租赁 NFT
    function test_borrow_success() public {
        uint256 tokenId = 0;
        uint256 rentalDays = 7;
        uint256 rent = dailyRent * rentalDays;
        uint256 totalPayment = rent + collateral;
        
        // taker 租赁 NFT
        vm.prank(taker);
        vm.deal(taker, 10 ether);
        
        bytes32 orderHash = lease.borrow{value: totalPayment}(
            maker,
            address(nft),
            tokenId,
            dailyRent,
            30,  // maxDays
            rentalDays
        );
        
        // 验证：NFT 在托管中
        assertTrue(lease.nftEscrow(address(nft), tokenId));
        
        // 验证：订单创建成功
        (
            address orderTaker,
            uint256 orderCollateral,
            ,
            ,
        ) = lease.orders(orderHash);
        
        assertEq(orderTaker, taker);
        assertEq(orderCollateral, collateral);
        
        // 验证：maker 有待提取租金
        assertEq(lease.pendingRent(maker), rent);
        
        console.log("OrderHash:", uint256(orderHash));
    }
    
    /// @notice 测试：支付不足应该失败
    function test_borrow_insufficient_payment() public {
        uint256 tokenId = 0;
        uint256 rentalDays = 7;
        uint256 rent = dailyRent * rentalDays;
        uint256 insufficientPayment = rent - 0.01 ether; // 少付
        
        vm.prank(taker);
        vm.deal(taker, 10 ether);
        
        vm.expectRevert(abi.encodeWithSignature("InsufficientPayment()"));
        lease.borrow{value: insufficientPayment}(
            maker,
            address(nft),
            tokenId,
            dailyRent,
            30,
            rentalDays
        );
    }
    
    /// @notice 测试：成功退还 NFT
    function test_returnNFT_success() public {
        // 1. 先租赁
        uint256 tokenId = 0;
        uint256 rentalDays = 7;
        uint256 rent = dailyRent * rentalDays;
        uint256 totalPayment = rent + collateral;
        
        vm.prank(taker);
        vm.deal(taker, 10 ether);
        
        bytes32 orderHash = lease.borrow{value: totalPayment}(
            maker,
            address(nft),
            tokenId,
            dailyRent,
            30,
            rentalDays
        );
        
        // 记录 taker 之前的余额
        uint256 takerBalanceBefore = taker.balance;
        
        // 2. 退还 NFT
        vm.prank(taker);
        lease.returnNFT(orderHash);
        
        // 验证：NFT 不在托管中
        assertFalse(lease.nftEscrow(address(nft), tokenId));
        
        // 验证：订单已删除 (taker 变为 address(0))
        (address orderTaker, , , , ) = lease.orders(orderHash);
        assertEq(orderTaker, address(0));
        
        console.log("Test returnNFT passed!");
    }
    
    /// @notice 测试：maker 提取租金
    function test_withdrawRent_success() public {
        // 1. 先租赁
        uint256 tokenId = 0;
        uint256 rentalDays = 7;
        uint256 rent = dailyRent * rentalDays;
        uint256 totalPayment = rent + collateral;
        
        vm.prank(taker);
        vm.deal(taker, 10 ether);
        
        bytes32 orderHash = lease.borrow{value: totalPayment}(
            maker,
            address(nft),
            tokenId,
            dailyRent,
            30,
            rentalDays
        );
        
        // 记录 maker 之前的余额
        uint256 makerBalanceBefore = maker.balance;
        
        // 2. 退还 NFT（这会把租金转给 maker）
        vm.prank(taker);
        lease.returnNFT(orderHash);
        
        // 3. 提取租金
        vm.prank(maker);
        lease.withdrawRent();
        
        // 验证：maker 收到了租金
        assertEq(maker.balance, makerBalanceBefore + rent);
        
        // 验证：pendingRent 归零
        assertEq(lease.pendingRent(maker), 0);
        
        console.log("Test withdrawRent passed!");
    }
    
    /// @notice 测试：非租客无法退还 NFT
    function test_returnNFT_not_renter() public {
        uint256 tokenId = 0;
        uint256 rentalDays = 7;
        uint256 rent = dailyRent * rentalDays;
        uint256 totalPayment = rent + collateral;
        
        vm.prank(taker);
        vm.deal(taker, 10 ether);
        
        bytes32 orderHash = lease.borrow{value: totalPayment}(
            maker,
            address(nft),
            tokenId,
            dailyRent,
            30,
            rentalDays
        );
        
        // 其他人尝试退还 - 应该失败
        address attacker = address(0x99);
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSignature("NotRenter()"));
        lease.returnNFT(orderHash);
    }
}
