// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "forge-std/interfaces/IERC20.sol";

interface IWstETH {
    function getStETHByWstETH(uint256 wstethAmount) external view returns (uint256);
    function stEthPerToken() external view returns (uint256);
    function getWstETHByStETH(uint256 stETHAmount) external view returns (uint256);
}

contract StEthAgentTreasury {
    // --- Errors ---
    error NotOwner();
    error NotAgent();
    error RecipientNotAllowed();
    error SpendExceedsCap();
    error CooldownNotElapsed();
    error InsufficientYield();
    error InvalidAddress();
    error InsufficientBalance();

    // --- Events ---
    event Deposited(address indexed caller, uint256 amountWstEth, uint256 principalAddedStEth);
    event YieldSpent(address indexed recipient, uint256 amountWstEth, uint256 spentValueStEth);
    event AgentUpdated(address indexed oldAgent, address indexed newAgent);
    event RecipientAdded(address indexed recipient);
    event RecipientRemoved(address indexed recipient);
    event SpendCapUpdated(uint256 newCap);
    event CooldownUpdated(uint256 newCooldown);
    event EmergencyWithdraw(address indexed to, uint256 amountWstEth);
    event WhitelistEnabledUpdated(bool enabled);

    // --- Immutables ---
    IWstETH public immutable WSTETH;
    IERC20 public immutable WSTETH_TOKEN;

    // --- State ---
    address public owner;
    address public agent;

    uint256 public principalFloorStEth;
    uint256 public spendCap;
    uint256 public cooldown;
    uint256 public lastSpendTimestamp;

    bool public whitelistEnabled = true;
    mapping(address => bool) public whitelistedRecipients;
    address[] private _whitelistList;
    mapping(address => uint256) private _whitelistIndex;

    // --- Modifiers ---
    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyAgent() {
        if (msg.sender != agent) revert NotAgent();
        _;
    }

    constructor(address _wsteth, address _owner) {
        if(_wsteth == address(0) || _owner == address(0)) revert InvalidAddress();
        WSTETH = IWstETH(_wsteth);
        WSTETH_TOKEN = IERC20(_wsteth);
        owner = _owner;
    }

    // --- Owner Functions ---

    /// @notice Deposit wstETH as principal. Caller must have approved this contract.
    function deposit(uint256 wstethAmount) external onlyOwner {
        uint256 stEthValue = WSTETH.getStETHByWstETH(wstethAmount);
        principalFloorStEth += stEthValue;

        WSTETH_TOKEN.transferFrom(msg.sender, address(this), wstethAmount);

        emit Deposited(msg.sender, wstethAmount, stEthValue);
    }

    /// @notice Set the agent address that can spend yield.
    function setAgent(address _agent) external onlyOwner {
        if (_agent == address(0)) revert InvalidAddress();
        address old = agent;
        agent = _agent;
        emit AgentUpdated(old, _agent);
    }

    /// @notice Add an address to the recipient whitelist.
    function addRecipient(address recipient) external onlyOwner {
        if (recipient == address(0)) revert InvalidAddress();
        if (whitelistedRecipients[recipient]) return;
        whitelistedRecipients[recipient] = true;
        _whitelistIndex[recipient] = _whitelistList.length;
        _whitelistList.push(recipient);
        emit RecipientAdded(recipient);
    }

    /// @notice Remove an address from the recipient whitelist.
    function removeRecipient(address recipient) external onlyOwner {
        if (!whitelistedRecipients[recipient]) return;
        whitelistedRecipients[recipient] = false;
        uint256 idx = _whitelistIndex[recipient];
        uint256 lastIdx = _whitelistList.length -1;
        if (idx != lastIdx) {
            address lastAddr = _whitelistList[lastIdx];
            _whitelistList[idx] = lastAddr;
            _whitelistIndex[lastAddr] = idx;
        }
        _whitelistList.pop();
        delete _whitelistIndex[recipient];
        emit RecipientRemoved(recipient);
    }

    /// @notice Set the maximum wstETH amount per spend transaction.
    function setSpendCap(uint256 _cap) external onlyOwner {
        spendCap = _cap;
        emit SpendCapUpdated(_cap);
    }

    /// @notice Set the cooldown period (in seconds) between agent spends.
    function setCooldown(uint256 _cooldown) external onlyOwner {
        cooldown = _cooldown;
        emit CooldownUpdated(_cooldown);
    }

    /// @notice Enable or disable whitelist enforcement.
    function setWhitelistEnabled(bool enabled) external onlyOwner {
        whitelistEnabled = enabled;
        emit WhitelistEnabledUpdated(enabled);
    }

    /// @notice Emergency withdraw all wstETH to the owner.
    function emergencyWithdraw() external onlyOwner {
        uint256 balance = WSTETH_TOKEN.balanceOf(address(this));
        principalFloorStEth = 0;
        WSTETH_TOKEN.transfer(owner, balance);
        emit EmergencyWithdraw(owner, balance);
    }

    // --- Agent Functions ---

    /// @notice Spend yield to a whitelisted recipient. Only callable by the agent.
    function spendYield(address recipient, uint256 wstethAmount) external onlyAgent {
        if (whitelistEnabled && !whitelistedRecipients[recipient]) revert RecipientNotAllowed();
        if (WSTETH_TOKEN.balanceOf(address(this)) < wstethAmount) revert InsufficientBalance();
        if (spendCap > 0 && wstethAmount > spendCap) revert SpendExceedsCap();
        if (cooldown > 0 && lastSpendTimestamp > 0 && block.timestamp < lastSpendTimestamp + cooldown) {
            revert CooldownNotElapsed();
        }

        uint256 spendValueStEth = WSTETH.getStETHByWstETH(wstethAmount);
        uint256 currentBalance = WSTETH_TOKEN.balanceOf(address(this));
        uint256 postSpendBalance = currentBalance - wstethAmount;
        uint256 postSpendValueStEth = WSTETH.getStETHByWstETH(postSpendBalance);
        if (postSpendValueStEth < principalFloorStEth) revert InsufficientYield();

        lastSpendTimestamp = block.timestamp;
        WSTETH_TOKEN.transfer(recipient, wstethAmount);

        emit YieldSpent(recipient, wstethAmount, spendValueStEth);
    }

    // --- View Functions ---

    /// @notice Returns the spendable yield in wstETH units.
    function availableYield() external view returns (uint256) {
        uint256 yieldStEth = _availableYieldStEth();
        if (yieldStEth == 0) return 0;
        return WSTETH.getWstETHByStETH(yieldStEth);
    }

    /// @notice Returns the principal floor in stETH units.
    function principalFloor() external view returns (uint256) {
        return principalFloorStEth;
    }

    /// @notice Returns the whitelist enabled status and current whitelisted addresses.
    function getPolicy() external view returns (bool enabled, address[] memory whitelistedList) {
        return (whitelistEnabled, _whitelistList);
    }

    /// @notice Validates a spend without executing it.
    function validateSpend(address recipient, uint256 wstethAmount) external view returns (bool) {
        if (WSTETH_TOKEN.balanceOf(address(this)) < wstethAmount) return false;
        if (whitelistEnabled && !whitelistedRecipients[recipient]) return false;
        return true;
    }

    // --- Internal ---

    function _availableYieldStEth() internal view returns (uint256) {
        uint256 balance = WSTETH_TOKEN.balanceOf(address(this));
        if (balance == 0) return 0;
        uint256 currentValueStEth = WSTETH.getStETHByWstETH(balance);
        if (currentValueStEth <= principalFloorStEth) return 0;
        return currentValueStEth - principalFloorStEth;
    }
}