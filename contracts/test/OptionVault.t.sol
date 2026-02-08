// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/OptionVault.sol";

contract OptionVaultTest is Test {
    OptionVault ov;
    address writer = makeAddr("writer");
    address buyer = makeAddr("buyer");
    uint256 PRICE = 2000e18;

    function setUp() public {
        ov = new OptionVault(PRICE, 250); // 2.5% fee
        vm.deal(writer, 100 ether);
        vm.deal(buyer, 100 ether);
    }

    function _writeCall() internal returns (uint256) {
        vm.prank(writer);
        return ov.writeOption{value: 10 ether}(OptionVault.OptionType.Call, 2200e18, 0.5 ether, 7 days);
    }

    function _writePut() internal returns (uint256) {
        vm.prank(writer);
        return ov.writeOption{value: 10 ether}(OptionVault.OptionType.Put, 1800e18, 0.3 ether, 7 days);
    }

    // ─── Constructor ─────────────────────────────────────────────────
    function test_constructor() public view {
        assertEq(ov.price(), PRICE);
        assertEq(ov.protocolFeeBps(), 250);
    }

    function test_constructor_zeroPrice() public {
        vm.expectRevert(bytes("zero price"));
        new OptionVault(0, 0);
    }

    function test_constructor_feeTooHigh() public {
        vm.expectRevert(bytes("fee too high"));
        new OptionVault(PRICE, 501);
    }

    // ─── Write ───────────────────────────────────────────────────────
    function test_writeCall() public {
        uint256 id = _writeCall();
        assertEq(id, 0);
        assertEq(ov.optionCount(), 1);
    }

    function test_write_zeroStrike() public {
        vm.prank(writer);
        vm.expectRevert(bytes("zero strike"));
        ov.writeOption{value: 1 ether}(OptionVault.OptionType.Call, 0, 0.1 ether, 7 days);
    }

    function test_write_zeroPremium() public {
        vm.prank(writer);
        vm.expectRevert(bytes("zero premium"));
        ov.writeOption{value: 1 ether}(OptionVault.OptionType.Call, 2200e18, 0, 7 days);
    }

    function test_write_tooShort() public {
        vm.prank(writer);
        vm.expectRevert(bytes("too short"));
        ov.writeOption{value: 1 ether}(OptionVault.OptionType.Call, 2200e18, 0.1 ether, 30 minutes);
    }

    function test_write_zeroCollateral() public {
        vm.prank(writer);
        vm.expectRevert(bytes("zero collateral"));
        ov.writeOption(OptionVault.OptionType.Call, 2200e18, 0.1 ether, 7 days);
    }

    // ─── Buy ─────────────────────────────────────────────────────────
    function test_buyOption() public {
        _writeCall();
        uint256 writerBal = writer.balance;
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);
        // Writer gets premium minus fee (2.5% of 0.5 = 0.0125)
        assertEq(writer.balance, writerBal + 0.4875 ether);
    }

    function test_buy_wrongPremium() public {
        _writeCall();
        vm.prank(buyer);
        vm.expectRevert(bytes("wrong premium"));
        ov.buyOption{value: 1 ether}(0);
    }

    function test_buy_selfBuy() public {
        _writeCall();
        vm.prank(writer);
        vm.expectRevert(bytes("self buy"));
        ov.buyOption{value: 0.5 ether}(0);
    }

    function test_buy_alreadyBought() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);
        vm.prank(makeAddr("buyer2"));
        vm.deal(makeAddr("buyer2"), 1 ether);
        vm.expectRevert(bytes("already bought"));
        ov.buyOption{value: 0.5 ether}(0);
    }

    // ─── Exercise Call ITM ───────────────────────────────────────────
    function test_exercise_callITM() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);

        ov.setPrice(2400e18); // ITM (above 2200 strike)
        vm.warp(block.timestamp + 7 days);

        uint256 buyerBal = buyer.balance;
        vm.prank(buyer);
        ov.exercise(0);
        assertTrue(buyer.balance > buyerBal); // got payout
    }

    function test_exercise_callOTM() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);

        ov.setPrice(2100e18); // OTM
        vm.warp(block.timestamp + 7 days);

        uint256 writerBal = writer.balance;
        vm.prank(buyer);
        ov.exercise(0);
        assertEq(writer.balance, writerBal + 10 ether); // collateral returned
    }

    // ─── Exercise Put ITM ────────────────────────────────────────────
    function test_exercise_putITM() public {
        _writePut();
        vm.prank(buyer);
        ov.buyOption{value: 0.3 ether}(0);

        ov.setPrice(1600e18); // ITM (below 1800 strike)
        vm.warp(block.timestamp + 7 days);

        uint256 buyerBal = buyer.balance;
        vm.prank(buyer);
        ov.exercise(0);
        assertTrue(buyer.balance > buyerBal);
    }

    function test_exercise_notBuyer() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);
        vm.warp(block.timestamp + 7 days);
        vm.prank(writer);
        vm.expectRevert(bytes("not buyer"));
        ov.exercise(0);
    }

    function test_exercise_notExpired() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);
        vm.prank(buyer);
        vm.expectRevert(bytes("not expired"));
        ov.exercise(0);
    }

    // ─── Expire ──────────────────────────────────────────────────────
    function test_expire_unsold() public {
        _writeCall();
        vm.warp(block.timestamp + 7 days);
        uint256 writerBal = writer.balance;
        ov.expire(0);
        assertEq(writer.balance, writerBal + 10 ether);
    }

    function test_expire_notExpired() public {
        _writeCall();
        vm.expectRevert(bytes("not expired"));
        ov.expire(0);
    }

    // ─── Views ───────────────────────────────────────────────────────
    function test_isITM_call() public {
        _writeCall();
        assertFalse(ov.isITM(0)); // 2000 < 2200
        ov.setPrice(2300e18);
        assertTrue(ov.isITM(0));
    }

    function test_isITM_put() public {
        _writePut();
        assertFalse(ov.isITM(0)); // 2000 > 1800
        ov.setPrice(1700e18);
        assertTrue(ov.isITM(0));
    }

    // ─── Admin ───────────────────────────────────────────────────────
    function test_collectFees() public {
        _writeCall();
        vm.prank(buyer);
        ov.buyOption{value: 0.5 ether}(0);
        uint256 ownerBal = address(this).balance;
        ov.collectFees();
        assertEq(address(this).balance, ownerBal + 0.0125 ether);
    }

    function test_collectFees_none() public {
        vm.expectRevert(bytes("no fees"));
        ov.collectFees();
    }

    receive() external payable {}
}
