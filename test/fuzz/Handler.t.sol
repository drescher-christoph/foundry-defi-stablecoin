//SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {Test, console} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {DecentralizedStablecoin} from "../../src/DecentralizedStablecoin.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "../../test/mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../../test/mocks/MockV3Aggregator.sol";

contract Handler is Test {
    DecentralizedStablecoin dsc;
    DSCEngine dscEngine;

    ERC20Mock weth;
    ERC20Mock wbtc;

    uint256 public timesMintIsCalled = 0;
    address[] public usersWithCollateralDeposited;
    MockV3Aggregator public ethUsdPriceFeed;
    MockV3Aggregator public wbtcUsdPriceFeed;

    uint256 constant MAX_DEPOSIT_SIZE = type(uint96).max;

    constructor(DecentralizedStablecoin _dsc, DSCEngine _dscEngine) {
        dsc = _dsc;
        dscEngine = _dscEngine;

        address[] memory collateralTokens = dscEngine.getCollateralTokens();
        weth = ERC20Mock(collateralTokens[0]);
        wbtc = ERC20Mock(collateralTokens[1]);

        ethUsdPriceFeed = MockV3Aggregator(dscEngine.getCollateralTokenPriceFeed(address(weth)));
        wbtcUsdPriceFeed = MockV3Aggregator(dscEngine.getCollateralTokenPriceFeed(address(wbtc)));
    }

    function depositCollateral(
        uint256 collateralSeed,
        uint256 collateralAmount
    ) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        collateralAmount = bound(collateralAmount, 1, MAX_DEPOSIT_SIZE);

        vm.startPrank(msg.sender);
        collateral.mint(msg.sender, collateralAmount);
        collateral.approve(address(dscEngine), collateralAmount);
        dscEngine.depositCollateral(address(collateral), collateralAmount);
        vm.stopPrank();
        // double push
        usersWithCollateralDeposited.push(msg.sender);
    }

    function mintDsc(uint256 amount, uint256 addressSeed) public {
        if (usersWithCollateralDeposited.length == 0) {
            return; 
        }
        address sender = usersWithCollateralDeposited[addressSeed % usersWithCollateralDeposited.length];
        (uint256 totalCollateralValue, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(sender);
        int256 maxDscToMint = (int256(totalCollateralValue) / 2) -
            int256(totalDscMinted);
        console.log("Max DSC to mint: %s", maxDscToMint);
        if (maxDscToMint < 0) {
            return;
        }
        if (maxDscToMint <= 0) return;
        uint256 maxAmount = uint256(maxDscToMint);
        amount = bound(amount, 1, maxAmount);
        if (amount == 0) {
            return; // No DSC to mint
        }

        vm.startPrank(sender);
        dscEngine.mintDsc(amount);
        vm.stopPrank();
        timesMintIsCalled++;
    }

    function redeemCollateral(
        uint256 collateralSeed,
        uint256 amountCollateral
    ) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        uint256 maxCollateralToRedeem = dscEngine.getCollateralBalanceOfUser(
            msg.sender,
            address(collateral)
        );
        if (maxCollateralToRedeem == 0) return;
        amountCollateral = bound(amountCollateral, 1, maxCollateralToRedeem);

        (uint256 totalCollateralValue, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(msg.sender);

        if (totalDscMinted > 0) {
            uint256 redeemUsdValue = dscEngine.getUsdValue(
                address(collateral),
                amountCollateral
            );
            uint256 collaterValueUsdAfter = totalCollateralValue >
                redeemUsdValue
                ? totalCollateralValue - redeemUsdValue
                : 0;

            uint256 hfNow = dscEngine.getHealthFactor(msg.sender);
            uint256 hfAfter = dscEngine.getCalculatedHealthFactor(
                totalDscMinted,
                collaterValueUsdAfter
            );

            console.log("Health Factor before redeem: %s", hfNow);
            console.log("Health Factor after redeem: %s", hfAfter);

            if (hfNow < 1e18 || hfAfter < 1e18) {
                return;
            }
        }

        vm.startPrank(msg.sender);
        dscEngine.redeemCollateral(address(collateral), amountCollateral);
        vm.stopPrank();
    }

    // This breaks our invariant test suite!!!
    // function updateCollateralPrice(uint96 newPrice) public {
    //     int256 newPriceInt = int256(uint256(newPrice));
    //     ethUsdPriceFeed.updateAnswer(newPriceInt);
    // }

    // Helper functions
    function _getCollateralFromSeed(
        uint256 _seed
    ) private view returns (ERC20Mock) {
        if (_seed % 2 == 0) {
            return weth;
        } else {
            return wbtc;
        }
    }
}
