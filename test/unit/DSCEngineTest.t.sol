// SPDX-License-Identifier: MIT
pragma solidity >=0.8.19 <0.9.0;

import {Test, console} from "forge-std/Test.sol";
import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DecentralizedStablecoin} from "../../src/DecentralizedStablecoin.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

contract DSCEngineTest is Test {
    DeployDSC deployer;
    DecentralizedStablecoin dsc;
    DSCEngine dscEngine;
    HelperConfig helperConfig;
    address ethUsdPriceFeed;
    address btcUsdPriceFeed;
    address weth;

    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18;
    uint256 private constant LIQUIDATION_THRESHOLD = 50; // 200% overcollateralized
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;
    uint256 private constant LIQUIDATIONS_BONUS = 10; // 10% bonus for liquidators

    address public USER = makeAddr("user");
    address public USER2 = makeAddr("user2");
    uint256 public constant AMOUNT_COLLATERAL = 10 ether;
    uint256 public constant STARTER_ERC20_BALANCE = 10 ether;

    modifier depositedCollateral() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL); // Approve the dscEngine to spend the user's WETH
        dscEngine.depositCollateral(weth, AMOUNT_COLLATERAL); // Deposit WETH as collateral
        vm.stopPrank();
        _;
    }

    /**
     * @dev This modifier deposits collateral and mints DSC for the user and creates the following situation:
     * USER has a collateral of 10 WETH
     * USER has 1000 DSC minted as debt
     * The health factor should be above 1, so the user can redeem collateral and burn
     * DSC without hitting liquidation.
     * @notice in this scenario, the eth price has to drop below $100/ETH to break the health factor
     * @notice the health factor is calculated as:
     * `(collateralValueInUsd * liquidationThreshold) / totalDscMinted`
     */
    modifier depositedCollateralAndMintDsc(address user) {
        vm.startPrank(user);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        dscEngine.depositCollateralAndMintDsc(weth, AMOUNT_COLLATERAL, 1000e18); // Mint 1000 DSC
        vm.stopPrank();
        _;
    }

    function setUp() public {
        deployer = new DeployDSC();
        (dsc, dscEngine, helperConfig) = deployer.run();
        (ethUsdPriceFeed, btcUsdPriceFeed, weth, , ) = helperConfig
            .activeNetworkConfig();

        ERC20Mock(weth).mint(USER, STARTER_ERC20_BALANCE * 2);
        ERC20Mock(weth).mint(USER2, STARTER_ERC20_BALANCE * 2);
    }

    // full test case (depossit, mint, redeem, burn, liquidate, etc.)
    function testFullCase() public {
        
    }

    ///////////////////////
    // Constructor Tests //
    ///////////////////////
    address[] public tokenAddresses;
    address[] public priceFeedAddresses;

    function testRevertsIfTokenLengthDoesntMatchPriceFeedLength() public {
        tokenAddresses.push(weth);
        priceFeedAddresses.push(ethUsdPriceFeed);
        priceFeedAddresses.push(btcUsdPriceFeed);

        vm.expectRevert(
            DSCEngine
                .DSCEngine_TokenAddressesAndPriceFeedAddressesLengthMismatch
                .selector
        );
        new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));
    }

    //////////////////
    // Price Tests //
    //////////////////
    function testGetUsdValue() public {
        uint256 ethAmount = 15e18;
        // 15e18 ETH at $2000 per ETH = $30,000
        uint256 expectedUsdValue = 30_000e18; // 30,000
        uint256 actualUsdValue = dscEngine.getUsdValue(weth, ethAmount);
        assertEq(
            expectedUsdValue,
            actualUsdValue,
            "USD value calculation is incorrect"
        );
    }

    function testGetTokenAmountFromUsd() public {
        uint256 usdAmount = 100 ether;
        uint256 expectedWethAmount = 0.05 ether; // $100 at $2000 per ETH
        uint256 actualWeth = dscEngine.getTokenAmountFromUsd(weth, usdAmount);
        assertEq(expectedWethAmount, actualWeth);
    }

    //////////////////////////////
    // Deposit Collateral Tests //
    //////////////////////////////
    function testRevertsIfCollateralZero() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);

        vm.expectRevert(DSCEngine.DSCEngine_NeedsMoreThenZero.selector);
        dscEngine.depositCollateral(weth, 0);
        vm.stopPrank();
    }

    function testRevertsWithUnapprovedCollateral() public {
        ERC20Mock mockToken = new ERC20Mock(
            "Mock Token",
            "MTK",
            USER,
            AMOUNT_COLLATERAL
        );
        vm.startPrank(USER);
        vm.expectRevert(
            abi.encodeWithSelector(
                DSCEngine.DSCEngine_NotAllowedToken.selector,
                address(mockToken)
            )
        );
        dscEngine.depositCollateral(address(mockToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    function testDepositCollateralAndGetAccountInfo()
        public
        depositedCollateral
    {
        (uint256 collateralValueInUsd, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(USER);
        uint256 expectedDepositedAmount = dscEngine.getTokenAmountFromUsd(
            weth,
            collateralValueInUsd
        );
        assertEq(totalDscMinted, 0, "Total DSC minted should be zero");
        assertEq(
            expectedDepositedAmount,
            AMOUNT_COLLATERAL,
            "Collateral value in USD should match the deposited amount"
        );
    }

    function testDepositAndMint() public depositedCollateralAndMintDsc(USER) {
        (uint256 oldCollateralValueInUsd, uint256 oldTotalDscMinted) = dscEngine
            .getAccountInformation(USER);
        uint256 expectedMintedDscAmount = dscEngine.getTokenAmountFromUsd(
            weth,
            oldCollateralValueInUsd
        );
        assertEq(oldTotalDscMinted, 1000e18, "Total DSC minted should be 1000");
        assertEq(
            expectedMintedDscAmount,
            AMOUNT_COLLATERAL,
            "Collateral value in USD should match the deposited amount"
        );
    }

    function testDepositAndMintDscManual() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );
        dscEngine.depositCollateralAndMintDsc(
            weth,
            AMOUNT_COLLATERAL,
            1000e18
        );
        vm.stopPrank();

        (uint256 collateralValueInUsd, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(USER);
        uint256 collateralAmountDeposited = dscEngine
            .getTokenAmountFromUsd(weth, collateralValueInUsd);
        assertEq(totalDscMinted, 1000e18, "Total DSC minted should be 1000");
        assertEq(
            collateralAmountDeposited,
            AMOUNT_COLLATERAL,
            "Collateral amount should match the deposited amount"
        );
    }

    ////////////////////////////////////
    // Redeem Collateral & Burn Tests //
    ////////////////////////////////////

    function testRedeemCollateralAndBurnAllDscMinted()
        public
        depositedCollateralAndMintDsc(USER)
    {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );
        dscEngine.redeemCollateralForDsc(
            weth,
            AMOUNT_COLLATERAL,
            1000e18 // Burn the 1000 DSC minted
        );
        vm.stopPrank();

        (uint256 collateralValueInUsd, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(USER);

        assertEq(
            totalDscMinted,
            0,
            "Total DSC minted should be zero after redeeming collateral and burning DSC"
        );
        assertGt(
            ERC20Mock(weth).balanceOf(USER),
            AMOUNT_COLLATERAL,
            "User should have collateral back after redeem"
        );
    }

    function testRedeemMoreCollateralThanDeposited()
        public
        depositedCollateralAndMintDsc(USER)
    {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                DSCEngine.DSCEngine_NotEnoughCollateralToRedeem.selector,
                weth,
                AMOUNT_COLLATERAL + 1 ether,
                AMOUNT_COLLATERAL
            )
        );
        dscEngine.redeemCollateralForDsc(
            weth,
            AMOUNT_COLLATERAL + 1 ether,
            1000e18
        );
        vm.stopPrank();
    }

    function testBurnMoreDSCThanMinted()
        public
        depositedCollateralAndMintDsc(USER)
    {
        vm.startPrank(USER);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            2000e18
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                DSCEngine.DSCEngine_NotEnoughDscToBurn.selector,
                USER,
                2000e18,
                1000e18
            )
        );
        dscEngine.redeemCollateralForDsc(weth, AMOUNT_COLLATERAL, 2000e18);
        vm.stopPrank();
    }

    function testRevertsIfHealthFactorBrokenOnRedeem()
        public
        depositedCollateralAndMintDsc(USER)
    {
        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(100e8);

        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        assertLt(healthFactor, 1e18, "Health Factor sollte unter 1 sein");

        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), 1 ether);

        uint256 newCollateral = AMOUNT_COLLATERAL - 1 ether;
        uint256 newCollateralUsd = dscEngine.getUsdValue(weth, newCollateral);
        (, uint256 totalDscMinted) = dscEngine.getAccountInformation(USER);
        uint256 newHealthFactor = (((newCollateralUsd * LIQUIDATION_THRESHOLD) /
            LIQUIDATION_PRECISION) * 1e18) / totalDscMinted;

        vm.expectRevert(
            abi.encodeWithSelector(
                DSCEngine.DSCEngine_HealthFactorBroken.selector,
                newHealthFactor
            )
        );

        dscEngine.redeemCollateral(weth, 1 ether);
        vm.stopPrank();
    }

    function testRevertsIfHealthFactorBrokenOnMint()
        public
        depositedCollateralAndMintDsc(USER)
    {
        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(500e8);

        uint256 healthFactor = dscEngine.getHealthFactor(USER);

        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), 1 ether);

        (uint256 collateralInUsd, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(USER);
        uint256 newTotalDscMinted = totalDscMinted + 3000e18;
    
        uint256 expectedHealthFactor = dscEngine.getCalculatedHealthFactor(
            newTotalDscMinted,
            collateralInUsd
        );

        // Mint more DSC to make the health factor break with price change
        vm.expectRevert(
            abi.encodeWithSelector(
                DSCEngine.DSCEngine_HealthFactorBroken.selector,
                expectedHealthFactor
            )
        );
        dscEngine.mintDsc(3000e18);
        vm.stopPrank();
    }

    ////////////////////////////////////
    // Health Factor Tests /////////////
    ////////////////////////////////////

    function testHealthFactorWithNoCollateral() public {
        vm.startPrank(USER);
        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        vm.stopPrank();
        assertEq(
            healthFactor,
            type(uint256).max,
            "Health factor should be max when no collateral is deposited"
        );
    }

    function testHealthFactorWhenUnderCollateralized()
        public
        depositedCollateralAndMintDsc(USER)
    {
        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(500e8);
        uint256 healthFactorAfterPriceChange = dscEngine.getHealthFactor(USER);
        assertLt(
            healthFactorAfterPriceChange,
            healthFactor,
            "Health factor should decrease when collateral value decreases"
        );
    }

    function testRescueHealthFactorWithBurning()
        public
        depositedCollateralAndMintDsc(USER)
    {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );

        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(100e8);
        uint256 healthFactorAfterPriceChange = dscEngine.getHealthFactor(USER);
        console.log(
            "Health Factor after price change: %s",
            healthFactorAfterPriceChange
        );

        assertLt(
            healthFactorAfterPriceChange,
            1e18,
            "Health factor should be less than 1 after price change"
        );

        // vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine_HealthFactorBroken.selector, healthFactorAfterPriceChange));
        dscEngine.redeemCollateralForDsc(
            weth,
            AMOUNT_COLLATERAL,
            1000e18 // Attempt to burn the 1000 DSC minted
        );

        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        console.log(
            "Health Factor after redeeming collateral: %s",
            healthFactor
        );

        assertLt(
            1e18,
            healthFactor,
            "Health factor should be 1 or more after redeeming collateral and burning DSC"
        );
        vm.stopPrank();
    }

    ////////////////////////////////////
    // Liquidation Tests ///////////////
    ////////////////////////////////////

    function testLiquidateOnHealthFactorBroken()
        public
        depositedCollateralAndMintDsc(USER)
        depositedCollateralAndMintDsc(USER2)
    {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        dscEngine.depositCollateral(weth, 5 ether);
        MockV3Aggregator(ethUsdPriceFeed).updateAnswer(100e8);
        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        assertLt(healthFactor, 1e18, "Health Factor sollte unter 1 sein");
        vm.stopPrank();

        vm.startPrank(USER2);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );

        dscEngine.liquidate(weth, USER, 1000e18);
        vm.stopPrank();

        console.log("USER2 WETH balance after liquidation: %s",
            ERC20Mock(weth).balanceOf(USER2)
        );

        uint256 newHealthFactor = dscEngine.getHealthFactor(USER);
        console.log("New Health Factor after liquidation: %s", newHealthFactor);
        assertGt(
            newHealthFactor,
            MIN_HEALTH_FACTOR,
            "Health factor should be greater than minimum after liquidation"
        );
    }

    function testLiquidateWhenHealthFactorNotBroken()
        public
        depositedCollateralAndMintDsc(USER)
        depositedCollateralAndMintDsc(USER2)
    {
        vm.startPrank(USER2);
        ERC20Mock(weth).approve(address(dscEngine), AMOUNT_COLLATERAL);
        DecentralizedStablecoin(address(dsc)).approve(
            address(dscEngine),
            1000e18
        );

        vm.expectRevert(DSCEngine.DSCEngine_HealthFactorOK.selector);
        dscEngine.liquidate(weth, USER2, 1 ether);
        vm.stopPrank();
    }

    ////////////////////////////////////
    // View Only Tests /////////////////
    ////////////////////////////////////

    function testGetAccountInformation() public depositedCollateralAndMintDsc(USER) {
        vm.startPrank(USER);
        (uint256 collateralValueInUsd, uint256 totalDscMinted) = dscEngine
            .getAccountInformation(USER);
        uint256 expectedCollateralAmount = dscEngine.getTokenAmountFromUsd(
            weth,
            collateralValueInUsd
        );
        assertEq(
            totalDscMinted,
            1000e18,
            "Total DSC minted should be 1000"
        );
        assertEq(
            expectedCollateralAmount,
            AMOUNT_COLLATERAL,
            "Collateral value in USD should match the deposited amount"
        );
        vm.stopPrank();
    }

    function testgetHealthFactor()
        public
        depositedCollateralAndMintDsc(USER)
    {
        vm.startPrank(USER);
        uint256 healthFactor = dscEngine.getHealthFactor(USER);
        assertGt(healthFactor, MIN_HEALTH_FACTOR, "Health factor should be above minimum");
        vm.stopPrank();
    }
}
