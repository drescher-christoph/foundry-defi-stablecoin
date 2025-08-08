// SPDX-License-Identifier: MIT

// This is considered an Exogenous, Decentralized, Anchored (pegged), Crypto Collateralized low volitility coin

// Layout of Contract:
// version
// imports
// interfaces, libraries, contracts
// errors
// Type declarations
// State variables
// Events
// Modifiers
// Functions

// Layout of Functions:
// constructor
// receive function (if exists)
// fallback function (if exists)
// external
// public
// internal
// private
// view & pure functions

/**
 * @title Decentralized Stablecoin
 * @author Christoph Drescher
 * Collateral: Exogenous (ETH & BTC)
 * Minting: Algorithmic
 * Relative Stability: Pegged to USD
 *
 * This is the contract meant to be governed by DSCEngine.sol. This contract is just the ERC-20
 * implementation of our stablecoin system.
 */
pragma solidity >=0.8.19 <0.9.0;

import {ERC20Burnable, ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "lib/openzeppelin-contracts/contracts/access/Ownable.sol";

contract DecentralizedStablecoin is ERC20Burnable, Ownable {
    error DSC__BurnAmountExceedsBalance(uint256 balance, uint256 amount);
    error DSC__BurnAmountZero();
    error DSC__NotZeroAddress();
    error DSC__MintAmountZero();

    constructor() ERC20("DecentralizedStableCoin", "DSC") Ownable(msg.sender) {}

    function burn(uint256 _amount) public override onlyOwner {
        uint256 balance = balanceOf(msg.sender);
        if (_amount <= 0) {
            revert DSC__BurnAmountZero();
        } else if (_amount > balance) {
            revert DSC__BurnAmountExceedsBalance(balance, _amount);
        } else {
            super.burn(_amount);
        }
    }

    function mint(
        address _to,
        uint256 _amount
    ) public onlyOwner returns (bool) {
        if (_to == address(0)) {
            revert DSC__NotZeroAddress();
        }
        if (_amount <= 0) {
            revert DSC__MintAmountZero();
        }
        _mint(_to, _amount);
        return true;
    }
}
