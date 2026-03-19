// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {StEthAgentTreasury, IWstETH} from "../src/StEthAgentTreasury.sol";

/// @dev Mock wstETH that allows controlling the exchange rate for deterministic testing.
contract MockWstETH is IERC20 {
    string public constant name = "Mock Wrapped stETH";
    string public constant symbol = "wstETH";
    uint8 public constant decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    // stETH per wstETH rate (scaled by 1e18). Starts at 1.15 stETH per wstETH.
    uint256 public rate = 1.15e18;

    function setRate(uint256 _rate) external {
        rate = _rate;
    }

    function getStETHByWstETH(uint256 wstethAmount) external view returns (uint256) {
        return (wstethAmount * rate) / 1e18;
    }

    function getWstETHByStETH(uint256 stethAmount) external view returns (uint256) {
        return (stethAmount * 1e18) / rate;
    }

    function stEthPerToken() external view returns (uint256) {
        return rate;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient balance");
        require(allowance[from][msg.sender] >= amount, "insufficient allowance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

contract StEthAgentTreasuryTest is Test {
    StEthAgentTreasury public treasury;
    MockWstETH public mockWstETH;

    address public owner = address(0xA11CE);
    address public agentAddr = address(0xA6E47);
    address public recipient1 = address(0xBEEF);
    address public recipient2 = address(0xCAFE);
    address public nobody = address(0xDEAD);

    uint256 constant DEPOSIT_AMOUNT = 100e18; // 100 wstETH

    function setUp() public {
        mockWstETH = new MockWstETH();
        treasury = new StEthAgentTreasury(address(mockWstETH), owner);

        // Fund owner with wstETH
        mockWstETH.mint(owner, 1000e18);

        // Owner approves treasury
        vm.prank(owner);
        mockWstETH.approve(address(treasury), type(uint256).max);

        // Owner sets agent
        vm.prank(owner);
        treasury.setAgent(agentAddr);

        // Owner whitelists recipient1
        vm.prank(owner);
        treasury.addRecipient(recipient1);
    }

    // ========== Deposit + Principal Floor Tests ==========

    function test_deposit_updatesPrincipalFloor() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // rate = 1.15, so 100 wstETH = 115 stETH principal floor
        uint256 expectedFloor = (DEPOSIT_AMOUNT * 1.15e18) / 1e18;
        assertEq(treasury.principalFloor(), expectedFloor);
        assertEq(mockWstETH.balanceOf(address(treasury)), DEPOSIT_AMOUNT);
    }

    function test_deposit_multipleDepositsAccumulate() public {
        vm.prank(owner);
        treasury.deposit(50e18);

        vm.prank(owner);
        treasury.deposit(50e18);

        uint256 expectedFloor = (100e18 * 1.15e18) / 1e18;
        assertEq(treasury.principalFloor(), expectedFloor);
    }

    function test_deposit_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.deposit(DEPOSIT_AMOUNT);
    }

    function test_deposit_emitsEvent() public {
        uint256 expectedStEth = (DEPOSIT_AMOUNT * 1.15e18) / 1e18;
        vm.expectEmit(true, false, false, true);
        emit StEthAgentTreasury.Deposited(owner, DEPOSIT_AMOUNT, expectedStEth);

        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
    }

    // ========== Yield Calculation Tests ==========

    function test_availableYield_zeroAfterDeposit() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // No rate change, so no yield
        assertEq(treasury.availableYield(), 0);
    }

    function test_availableYield_afterRateIncrease() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // Simulate yield by increasing rate from 1.15 to 1.20
        mockWstETH.setRate(1.20e18);

        // Current value = 100 * 1.20 = 120 stETH
        // Principal floor = 100 * 1.15 = 115 stETH
        // Yield in stETH = 5 stETH
        // Yield in wstETH = 5 / 1.20 ≈ 4.166... wstETH
        uint256 yield = treasury.availableYield();
        uint256 expectedYieldStEth = 5e18;
        uint256 expectedYieldWstEth = (expectedYieldStEth * 1e18) / 1.20e18;
        assertApproxEqAbs(yield, expectedYieldWstEth, 1); // allow 1 wei rounding
    }

    function test_availableYield_zeroAfterNegativeRebase() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // Simulate slashing: rate drops from 1.15 to 1.10
        mockWstETH.setRate(1.10e18);

        // Current value = 100 * 1.10 = 110 < principal 115
        assertEq(treasury.availableYield(), 0);
    }

    // ========== Agent Spend Tests ==========

    function test_spendYield_withinLimits() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // Increase rate to generate yield
        mockWstETH.setRate(1.20e18);

        uint256 yieldAvailable = treasury.availableYield();
        assertTrue(yieldAvailable > 0);

        // Agent spends half the available yield
        uint256 spendAmount = yieldAvailable / 2;

        vm.prank(agentAddr);
        treasury.spendYield(recipient1, spendAmount);

        // Recipient received wstETH
        assertEq(mockWstETH.balanceOf(recipient1), spendAmount);

        // Principal invariant holds: remaining value >= principal floor
        uint256 remaining = mockWstETH.balanceOf(address(treasury));
        uint256 remainingStEth = (remaining * 1.20e18) / 1e18;
        assertGe(remainingStEth, treasury.principalFloor());
    }

    function test_spendYield_cannotSpendPrincipal() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // Small rate increase
        mockWstETH.setRate(1.16e18);

        uint256 yieldAvailable = treasury.availableYield();

        // Try to spend more than yield
        uint256 tooMuch = yieldAvailable + 1e18;

        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.InsufficientYield.selector);
        treasury.spendYield(recipient1, tooMuch);
    }

    function test_spendYield_cannotSpendWithNoYield() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // No rate change, yield = 0
        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.InsufficientYield.selector);
        treasury.spendYield(recipient1, 1e18);
    }

    function test_spendYield_emitsEvent() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        mockWstETH.setRate(1.20e18);
        uint256 spendAmount = 1e18;
        uint256 spendValueStEth = (spendAmount * 1.20e18) / 1e18;

        vm.expectEmit(true, false, false, true);
        emit StEthAgentTreasury.YieldSpent(recipient1, spendAmount, spendValueStEth);

        vm.prank(agentAddr);
        treasury.spendYield(recipient1, spendAmount);
    }

    // ========== Permission Tests ==========

    function test_spendYield_onlyAgent() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotAgent.selector);
        treasury.spendYield(recipient1, 1e18);
    }

    function test_spendYield_ownerCannotSpendAsAgent() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(owner);
        vm.expectRevert(StEthAgentTreasury.NotAgent.selector);
        treasury.spendYield(recipient1, 1e18);
    }

    function test_spendYield_recipientNotWhitelisted() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.RecipientNotAllowed.selector);
        treasury.spendYield(recipient2, 1e18); // recipient2 not whitelisted
    }

    function test_spendYield_exceedsPerTxCap() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        // Set spend cap to 0.5 wstETH
        vm.prank(owner);
        treasury.setSpendCap(0.5e18);

        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.SpendExceedsCap.selector);
        treasury.spendYield(recipient1, 1e18);
    }

    function test_spendYield_withinCap() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(owner);
        treasury.setSpendCap(2e18);

        vm.prank(agentAddr);
        treasury.spendYield(recipient1, 1e18); // 1 < 2, should succeed
        assertEq(mockWstETH.balanceOf(recipient1), 1e18);
    }

    function test_spendYield_cooldownNotElapsed() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        // Set 1 hour cooldown
        vm.prank(owner);
        treasury.setCooldown(3600);

        // First spend succeeds
        vm.prank(agentAddr);
        treasury.spendYield(recipient1, 0.5e18);

        // Second spend immediately should fail
        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.CooldownNotElapsed.selector);
        treasury.spendYield(recipient1, 0.5e18);
    }

    function test_spendYield_cooldownElapsed() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(owner);
        treasury.setCooldown(3600);

        // First spend
        vm.prank(agentAddr);
        treasury.spendYield(recipient1, 0.5e18);

        // Warp past cooldown
        vm.warp(block.timestamp + 3601);

        // Second spend should succeed
        vm.prank(agentAddr);
        treasury.spendYield(recipient1, 0.5e18);
        assertEq(mockWstETH.balanceOf(recipient1), 1e18);
    }

    function test_addRemoveRecipient() public {
        vm.prank(owner);
        treasury.addRecipient(recipient2);
        assertTrue(treasury.whitelistedRecipients(recipient2));

        vm.prank(owner);
        treasury.removeRecipient(recipient2);
        assertFalse(treasury.whitelistedRecipients(recipient2));
    }

    function test_addRecipient_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.addRecipient(recipient2);
    }

    function test_removeRecipient_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.removeRecipient(recipient1);
    }

    function test_setAgent_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.setAgent(nobody);
    }

    function test_setSpendCap_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.setSpendCap(1e18);
    }

    function test_setCooldown_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.setCooldown(3600);
    }

    // ========== Emergency Withdraw Tests ==========

    function test_emergencyWithdraw() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        uint256 ownerBalBefore = mockWstETH.balanceOf(owner);

        vm.prank(owner);
        treasury.emergencyWithdraw();

        assertEq(mockWstETH.balanceOf(address(treasury)), 0);
        assertEq(mockWstETH.balanceOf(owner), ownerBalBefore + DEPOSIT_AMOUNT);
        assertEq(treasury.principalFloor(), 0);
    }

    function test_emergencyWithdraw_onlyOwner() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.emergencyWithdraw();
    }

    function test_emergencyWithdraw_emitsEvent() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        vm.expectEmit(true, false, false, true);
        emit StEthAgentTreasury.EmergencyWithdraw(owner, DEPOSIT_AMOUNT);

        vm.prank(owner);
        treasury.emergencyWithdraw();
    }

    // ========== Principal Invariant Tests ==========

    function test_principalInvariant_afterMultipleSpends() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        // Generate significant yield
        mockWstETH.setRate(1.30e18); // ~13% yield

        uint256 principalFloor = treasury.principalFloor();

        // Spend yield in multiple transactions
        uint256 yieldAvailable = treasury.availableYield();
        uint256 spendPerTx = yieldAvailable / 3;

        for (uint256 i = 0; i < 3; i++) {
            vm.prank(agentAddr);
            treasury.spendYield(recipient1, spendPerTx);
        }

        // Principal invariant holds
        uint256 remainingBalance = mockWstETH.balanceOf(address(treasury));
        uint256 remainingValueStEth = (remainingBalance * 1.30e18) / 1e18;
        assertGe(remainingValueStEth, principalFloor);
    }

    function test_agentCannotReducePrincipalFloor() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);

        uint256 floorBefore = treasury.principalFloor();

        // Even with yield, spending doesn't change principalFloorStEth
        mockWstETH.setRate(1.20e18);
        uint256 yieldAvailable = treasury.availableYield();

        vm.prank(agentAddr);
        treasury.spendYield(recipient1, yieldAvailable);

        // Principal floor unchanged
        assertEq(treasury.principalFloor(), floorBefore);
    }

    // ========== Constructor Tests ==========

    function test_constructor_rejectsZeroWstETH() public {
        vm.expectRevert(StEthAgentTreasury.InvalidAddress.selector);
        new StEthAgentTreasury(address(0), owner);
    }

    function test_constructor_rejectsZeroOwner() public {
        vm.expectRevert(StEthAgentTreasury.InvalidAddress.selector);
        new StEthAgentTreasury(address(mockWstETH), address(0));
    }

    function test_setAgent_rejectsZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(StEthAgentTreasury.InvalidAddress.selector);
        treasury.setAgent(address(0));
    }

    function test_addRecipient_rejectsZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(StEthAgentTreasury.InvalidAddress.selector);
        treasury.addRecipient(address(0));
    }

    // ========== Whitelist Toggle Tests ==========

    function test_setWhitelistEnabled_onlyOwner() public {
        vm.prank(nobody);
        vm.expectRevert(StEthAgentTreasury.NotOwner.selector);
        treasury.setWhitelistEnabled(false);
    }

    function test_setWhitelistEnabled_disablesWhitelist() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        // recipient2 is notwhitelisted, but whitelist is disabled
        vm.prank(owner);
        treasury.setWhitelistEnabled(false);

        vm.prank(agentAddr);
        treasury.spendYield(recipient2, 1e18);
        assertEq(mockWstETH.balanceOf(recipient2), 1e18);
    }

    function test_setWhitelistEnabled_reEnablesWhitelist() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(owner);
        treasury.setWhitelistEnabled(false);

        vm.prank(agentAddr);
        treasury.spendYield(recipient2, 1e18);

        vm.prank(owner);
        treasury.setWhitelistEnabled(true);

        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.RecipientNotAllowed.selector);
        treasury.spendYield(recipient2, 1e18);
    }

    function test_setWhitelistEnabled_emitsEvent() public {
        vm.expectEmit(false, false, false, true);
        emit StEthAgentTreasury.WhitelistEnabledUpdated(false);

        vm.prank(owner);
        treasury.setWhitelistEnabled(false);
    }

    // ========== Whitelist Set Tests ==========

    function test_getPolicy_returnsCorrectList() public {
        vm.prank(owner);
        treasury.addRecipient(recipient1);
        vm.prank(owner);
        treasury.addRecipient(recipient2);

        (bool enabled, address[] memory list) = treasury.getPolicy();
        assertTrue(enabled);
        assertEq(list.length, 2);
    }

    function test_getPolicy_emptyList() public {
        StEthAgentTreasury freshTreasury = new StEthAgentTreasury(address(mockWstETH), owner);
        vm.prank(owner);
        freshTreasury.setAgent(agentAddr);

        (bool enabled, address[] memory list) = freshTreasury.getPolicy();
        assertTrue(enabled);
        assertEq(list.length, 0);
    }

    function test_removeRecipient_swapAndPop() public {
        vm.prank(owner);
        treasury.addRecipient(recipient1);
        vm.prank(owner);
        treasury.addRecipient(recipient2);

        vm.prank(owner);
        treasury.removeRecipient(recipient1);

        (, address[] memory list) = treasury.getPolicy();
        assertEq(list.length, 1);
        assertEq(list[0], recipient2);
    }

    function test_addRecipient_noDuplicate() public {
        vm.prank(owner);
        treasury.addRecipient(recipient1);
        vm.prank(owner);
        treasury.addRecipient(recipient1);

        (,address[] memory list) = treasury.getPolicy();
        assertEq(list.length, 1);
    }

    // ========== validateSpend Tests ==========

    function test_validateSpend_returnsTrueForValidSpend() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        bool valid = treasury.validateSpend(recipient1, 1e18);
        assertTrue(valid);
    }

    function test_validateSpend_returnsFalseWhenInsufficientBalance() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        bool valid = treasury.validateSpend(recipient1, DEPOSIT_AMOUNT + 1);
        assertFalse(valid);
    }

    function test_validateSpend_returnsFalseWhenWhitelistEnabledAndNotWhitelisted() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        bool valid = treasury.validateSpend(recipient2, 1e18);
        assertFalse(valid);
    }

    function test_validateSpend_returnsTrueWhenWhitelistDisabled() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        vm.prank(owner);
        treasury.setWhitelistEnabled(false);

        bool valid = treasury.validateSpend(recipient2, 1e18);
        assertTrue(valid);
    }

    // ========== spendYield Balance Check Tests ==========

    function test_spendYield_revertsOnInsufficientBalance() public {
        vm.prank(owner);
        treasury.deposit(DEPOSIT_AMOUNT);
        mockWstETH.setRate(1.20e18);

        // Manually reduce balance by draining to another address
        vm.prank(owner);
        treasury.emergencyWithdraw();

        // Re-deposit a smaller amount
        mockWstETH.mint(owner, 1e18);
        vm.prank(owner);
        mockWstETH.approve(address(treasury), type(uint256).max);
        vm.prank(owner);
        treasury.deposit(1e18);
        vm.prank(owner);
        treasury.setSpendCap(0);

        // Try to spend more than available
        vm.prank(agentAddr);
        vm.expectRevert(StEthAgentTreasury.InsufficientBalance.selector);
        treasury.spendYield(recipient1, 2e18);
    }
}

/// @dev Fork test that runs against mainnet wstETH. Requires ETH_RPC_URL env var.
contract StEthAgentTreasuryForkTest is Test {
    StEthAgentTreasury public treasury;

    address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    // A known large wstETH holder for impersonation
    address constant WHALE = 0x3c22ec75ea5D745c78fc84762F7F1E6D82a2c5BF;

    address public owner;
    address public agentAddr = address(0xA6E47);
    address public recipient = address(0xBEEF);

    function setUp() public {
        // Only run with a fork: this test interacts with mainnet addresses.
        string memory rpcUrl;
        try vm.envString("ETH_RPC_URL") returns (string memory url) {
            rpcUrl = url;
        } catch {
            vm.skip(true);
        }
        // If the RPC provider is rate-limited/unavailable, skip to keep unit tests stable.
        try vm.createSelectFork(rpcUrl) returns (uint256) {} catch {
            vm.skip(true);
        }

        owner = address(this);
        treasury = new StEthAgentTreasury(WSTETH, owner);

        // Setup permissions
        treasury.setAgent(agentAddr);
        treasury.addRecipient(recipient);

        // Fund owner with wstETH from whale
        uint256 whaleBalance = IERC20(WSTETH).balanceOf(WHALE);
        if (whaleBalance < 10e18) {
            vm.skip(true);
        }
        vm.prank(WHALE);
        IERC20(WSTETH).transfer(owner, 10e18);

        IERC20(WSTETH).approve(address(treasury), type(uint256).max);
    }

    function test_fork_depositAndPrincipalFloor() public {
        treasury.deposit(5e18);

        uint256 floor = treasury.principalFloor();
        uint256 expectedFloor = IWstETH(WSTETH).getStETHByWstETH(5e18);
        assertEq(floor, expectedFloor);
    }

    function test_fork_availableYieldIsZeroAfterDeposit() public {
        treasury.deposit(5e18);

        // Yield should be 0 or very small (rounding) immediately after deposit
        uint256 yield = treasury.availableYield();
        assertLe(yield, 1); // allow 1 wei rounding
    }

    function test_fork_viewFunctionsWork() public {
        treasury.deposit(5e18);

        uint256 floor = treasury.principalFloor();
        assertTrue(floor > 0);

        // available yield should be tiny or zero
        uint256 yield = treasury.availableYield();
        assertLe(yield, 1);
    }
}
