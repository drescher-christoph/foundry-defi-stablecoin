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

/*
 * @title DSCEngine
 * @author Patrick Collins
 *
 * The system is designed to be as minimal as possible, and have the tokens maintain a 1 token == $1 peg at all times.
 * This is a stablecoin with the properties:
 * - Exogenously Collateralized
 * - Dollar Pegged
 * - Algorithmically Stable
 *
 * It is similar to DAI if DAI had no governance, no fees, and was backed by only WETH and WBTC.
 *
 * Our DSC system should always be "overcollateralized". At no point, should the value of
 * all collateral < the $ backed value of all the DSC.
 *
 * @notice This contract is the core of the Decentralized Stablecoin system. It handles all the logic
 * for minting and redeeming DSC, as well as depositing and withdrawing collateral.
 * @notice This contract is based on the MakerDAO DSS system
 */
pragma solidity >=0.8.19 <0.9.0;

import {DecentralizedStablecoin} from "./DecentralizedStablecoin.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {OracleLib} from "./libraries/OracleLib.sol";

contract DSCEngine is ReentrancyGuard {
    ///////////////////
    // Errors /////////
    ///////////////////
    error DSCEngine_NeedsMoreThenZero();
    error DSCEngine_TokenAddressesAndPriceFeedAddressesLengthMismatch();
    error DSCEngine_NotAllowedToken(address token);
    error DSCEngine_TransferFailed();
    error DSCEngine_HealthFactorBroken(uint256 healthFactor);
    error DSCEngine_HealthFactorOK();
    error DSCEngine_MintFailed();
    error DSCEngine_HealthFactorNotImproved();
    error DSCEngine_PriceIsZero(
        address token,
        uint256 price
    );
    error DSCEngine_NotEnoughCollateralToRedeem(
        address token,
        uint256 amountCollateralToRedeem,
        uint256 amountActualCollateral
    );
    error DSCEngine_NotEnoughDscToBurn(
        address user,
        uint256 amountDscToBurn,
        uint256 amountDscMinted
    );

    ///////////////////
    // types //////////
    ///////////////////
    using OracleLib for AggregatorV3Interface;

    ///////////////////
    // State Variables
    ///////////////////
    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18; 
    uint256 private constant LIQUIDATION_THRESHOLD = 50; // 200% overcollateralized
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;
    uint256 private constant LIQUIDATIONS_BONUS = 10; // 10% bonus for liquidators

    DecentralizedStablecoin private immutable i_dsc;
    mapping(address token => address priceFeed) private s_priceFeeds;
    mapping(address user => mapping(address token => uint256 amount))
        private s_collateralDeposits;
    mapping(address user => uint256 amount) private s_dscMinted;
    address[] private s_collateralTokens;

    ///////////////////
    // Events
    ///////////////////
    event CollateralDeposited(
        address indexed user,
        address indexed tokenCollateralAddress,
        uint256 amountCollateral
    );
    event CollateralRedeemed(
        address indexed redeemedFrom,
        address indexed redeemedTo,
        address indexed tokenCollateralAddress,
        uint256 amountCollateral
    );

    ///////////////////
    // Modifiers
    ///////////////////
    modifier moreThanZero(uint256 _amount) {
        if (_amount == 0) {
            revert DSCEngine_NeedsMoreThenZero();
        }
        _;
    }

    modifier isAllowedToken(address _token) {
        if (s_priceFeeds[_token] == address(0)) {
            revert DSCEngine_NotAllowedToken(_token);
        }
        _;
    }

    ///////////////////
    // Functions
    ///////////////////
    constructor(
        address[] memory tokenAddresses,
        address[] memory priceFeedAddresses,
        address dscAddress
    ) {
        if (tokenAddresses.length != priceFeedAddresses.length) {
            revert DSCEngine_TokenAddressesAndPriceFeedAddressesLengthMismatch();
        }
        for (uint256 i = 0; i < tokenAddresses.length; i++) {
            s_priceFeeds[tokenAddresses[i]] = priceFeedAddresses[i];
            s_collateralTokens.push(tokenAddresses[i]);
        }
        i_dsc = DecentralizedStablecoin(dscAddress);
    }

    ///////////////////
    // External Functions
    ///////////////////
    /**
     *  @notice follows CEI (checks - effects - interactions) pattern
     * @param tokenCollateralAddress The address of the collateral token to deposit
     * @param collateralAmount the amount of collateral to deposit
     * @param amountDscToMint the amount of DSC to mint
     * @notice this function deposits collateral and mints DSC to the caller's address in one function
     */
    function depositCollateralAndMintDsc(
        address tokenCollateralAddress,
        uint256 collateralAmount,
        uint256 amountDscToMint
    ) external {
        depositCollateral(tokenCollateralAddress, collateralAmount);
        mintDsc(amountDscToMint);
    }

    /**
     *  @notice follows CEI (checks - effects - interactions) pattern
     * @param tokenCollateralAddress The address of the collateral token to deposit
     * @param amountCollateral the amount of collateral to deposit
     */
    function depositCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral
    )
        public
        moreThanZero(amountCollateral)
        isAllowedToken(tokenCollateralAddress)
        nonReentrant
    {
        s_collateralDeposits[msg.sender][
            tokenCollateralAddress
        ] += amountCollateral;
        emit CollateralDeposited(
            msg.sender,
            tokenCollateralAddress,
            amountCollateral
        );

        bool success = IERC20(tokenCollateralAddress).transferFrom(
            msg.sender,
            address(this),
            amountCollateral
        );
        if (!success) {
            revert DSCEngine_TransferFailed();
        }
    }

    /**
     * @notice follows CEI (checks - effects - interactions) pattern
     * @param tokenCollateralAddress The address of the collateral token to redeem
     * @param amountCollateral the amount of collateral to redeem
     * @param amountDscToBurn the amount of DSC to burn
     * @notice this function redeems collateral and burns DSC from the caller's address in one function
     */
    function redeemCollateralForDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDscToBurn
    ) external {
        burnDsc(amountDscToBurn);
        redeemCollateral(tokenCollateralAddress, amountCollateral);
    }

    /**
     * @notice follows CEI (checks - effects - interactions) pattern
     * @param tokenCollateralAddress The address of the collateral token to redeem
     * @param collateralAmount the amount of collateral to redeem
     * @notice this function redeems collateral
     */
    function redeemCollateral(
        address tokenCollateralAddress,
        uint256 collateralAmount
    ) public moreThanZero(collateralAmount) nonReentrant {
        _redemmCollateral(
            tokenCollateralAddress,
            collateralAmount,
            msg.sender,
            msg.sender
        );
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    ///////////////////
    // Public Functions
    ///////////////////
    /**
     * @notice mints DSC tokens to the callers address
     * @param amountDscToMint The amount of DSC tokens to mint to the caller's address
     * @notice they must have moore collateral value than the minimum minimum threshold
     */
    function mintDsc(
        uint256 amountDscToMint
    ) public moreThanZero(amountDscToMint) nonReentrant {
        s_dscMinted[msg.sender] += amountDscToMint;
        _revertIfHealthFactorIsBroken(msg.sender);
        bool minted = i_dsc.mint(msg.sender, amountDscToMint);
        if (!minted) {
            revert DSCEngine_MintFailed();
        }
    }

    function burnDsc(uint256 amount) public moreThanZero(amount) {
        _burnDsc(amount, msg.sender, msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender); // probably not needed here, but good to have
    }

    /**
     *
     * @param collateral The erc20 collateral address to liquidate from the user
     * @param user The user who has broken the health factor. Their _healthFactor should be below MIN_HEALTH_FACTOR
     * @param debtToCover The amount of DSC you want to burn to improve the users health factor
     * @notice You can partially liquidate a user, or fully liquidate them.
     * @notice You will get a liquidation bonus for taking the users funds
     * @notice This function working assumes the protocol will be roughly 200% overcollateralized in order for this to work
     * @notice A known bug would be if the protocol were 100% or less collaterized, then we wouldn't be able to incentivize liquidators
     * For example, if the price of the collateral plummeted before anyone could be liquidated.
     *
     */
    function liquidate(
        address collateral,
        address user,
        uint256 debtToCover
    ) external moreThanZero(debtToCover) nonReentrant {
        uint256 startingUserHealthFactor = _healthFactor(user);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            revert DSCEngine_HealthFactorOK();
        }
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUsd(
            collateral,
            debtToCover
        );

        uint256 liquidationBonus = (tokenAmountFromDebtCovered *
            LIQUIDATIONS_BONUS) / LIQUIDATION_PRECISION;

        uint256 totalCollateralToRedeem = tokenAmountFromDebtCovered +
            liquidationBonus;
        _redemmCollateral(
            collateral,
            totalCollateralToRedeem,
            user,
            msg.sender
        );
        _burnDsc(debtToCover, user, msg.sender);

        uint256 endingUserHealthFactor = _healthFactor(user);
        if (endingUserHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine_HealthFactorNotImproved();
        }
        _revertIfHealthFactorIsBroken(user);
    }

    ///////////////////
    // Internal & Private View Functions
    ///////////////////

    /**
     * 
     * @dev Low-level internal function, do not call unless the function calling
     *  it is checking for health factors being broken
     */
    function _burnDsc(uint256 amountDscToBurn, address onBehalfOf, address dscFrom) private {
        if (s_dscMinted[onBehalfOf] < amountDscToBurn) {
            revert DSCEngine_NotEnoughDscToBurn(
                onBehalfOf,
                amountDscToBurn,
                s_dscMinted[onBehalfOf]
            );
        }
        s_dscMinted[onBehalfOf] -= amountDscToBurn;
        bool success = i_dsc.transferFrom(dscFrom, address(this), amountDscToBurn);
        if (!success) {
            revert DSCEngine_TransferFailed();
        }
        i_dsc.burn(amountDscToBurn);
    }

    function _redemmCollateral(
        address tokenCollateralAddress,
        uint256 collateralAmount,
        address from,
        address to
    ) private {
        if (s_collateralDeposits[from][tokenCollateralAddress] < collateralAmount) {
            revert DSCEngine_NotEnoughCollateralToRedeem(
                tokenCollateralAddress,
                collateralAmount,
                s_collateralDeposits[from][tokenCollateralAddress]
            );
        }
        s_collateralDeposits[from][tokenCollateralAddress] -= collateralAmount;
        emit CollateralRedeemed(
            from,
            to,
            tokenCollateralAddress,
            collateralAmount
        );
        bool success = IERC20(tokenCollateralAddress).transfer(
            to,
            collateralAmount
        );
        if (!success) {
            revert DSCEngine_TransferFailed();
        }
    }

    /**
     * returns how close a user is to liquidation, if a user goes below 1, they are liquidatable
     * @param user The address of the user to check the health factor for
     */
    function _healthFactor(address user) private view returns (uint256) {
        (
            uint256 totalCollateralValue,
            uint256 totalDscMinted
        ) = _getAccountInformation(user);
        if (totalDscMinted == 0) return type(uint256).max;
        uint256 collateralAdjustedForThreshold = (totalCollateralValue *
            LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        return (collateralAdjustedForThreshold * PRECISION) / totalDscMinted;
    }

    function _calculateHealthFactor(
        uint256 totalDscMinted,
        uint256 collateralValueInUsd
    )
        internal
        pure
        returns (uint256)
    {
        if (totalDscMinted == 0) return type(uint256).max;
        uint256 collateralAdjustedForThreshold = (collateralValueInUsd * LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        return (collateralAdjustedForThreshold * PRECISION) / totalDscMinted;
    }

    function _getAccountInformation(
        address user
    )
        private
        view
        returns (uint256 totalCollateralValueInUsdc, uint256 totalDscMinted)
    {
        totalDscMinted = s_dscMinted[user];
        totalCollateralValueInUsdc = getAccountCollateralValue(user);
    }

    function _revertIfHealthFactorIsBroken(address user) internal view {
        uint256 userHealthFactor = _healthFactor(user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine_HealthFactorBroken(userHealthFactor);
        }
    }

    ///////////////////
    // Public & External View Functions
    ///////////////////
    /**
     * @notice This function returns the amount of tokens you can get for a given USD amount in wei
     */
    function getTokenAmountFromUsd(
        address token,
        uint256 usdAmountInWei
    ) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(
            s_priceFeeds[token]
        );
        (, int256 price, , , ) = priceFeed.staleCheckLatestRoundData();

        if (price <= 0) {
            revert DSCEngine_PriceIsZero(token, uint256(price));
        }

        return
            (usdAmountInWei * PRECISION) /
            (uint256(price) * ADDITIONAL_FEED_PRECISION);
    }

    function getAccountCollateralValue(
        address user
    ) public view returns (uint256 totalCollateralValueInUsdc) {
        for (uint256 i = 0; i < s_collateralTokens.length; i++) {
            address token = s_collateralTokens[i];
            uint256 amount = s_collateralDeposits[user][token];
            if (amount > 0) {
                totalCollateralValueInUsdc += getUsdValue(token, amount);
            }
        }
        return totalCollateralValueInUsdc;
    }

    function getUsdValue(
        address _token,
        uint256 _amount
    ) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(
            s_priceFeeds[_token]
        );
        (, int256 price, , , ) = priceFeed.latestRoundData();
        return
            (uint256(price) * ADDITIONAL_FEED_PRECISION * _amount) / PRECISION;
    }

    function getAccountInformation(address user) external view returns (
        uint256 totalCollateralValueInUsdc,
        uint256 totalDscMinted
    ) {
        (
            totalCollateralValueInUsdc,
            totalDscMinted
        ) = _getAccountInformation(user);
    }

    function getHealthFactor(address user) external view returns (uint256) {
        return _healthFactor(user);
    }

    function getCalculatedHealthFactor(
        uint256 totalDscMinted,
        uint256 collateralValueInUsd
    ) external pure returns (uint256) {
        return _calculateHealthFactor(totalDscMinted, collateralValueInUsd);
    }

    function getCollateralTokens() external view returns (address[] memory) {
        return s_collateralTokens;
    }

    function getCollateralBalanceOfUser(address user, address token) external view returns (uint256) {
        return s_collateralDeposits[user][token];
    }

    function getLiquidationThreshold() external pure returns (uint256) {
        return LIQUIDATION_THRESHOLD;
    }
    function getLiquidationBonus() external pure returns (uint256) {
        return LIQUIDATIONS_BONUS;
    }

    function getCollateralTokenPriceFeed(address token) external view returns (address) {
        return s_priceFeeds[token];
    }
    
}
