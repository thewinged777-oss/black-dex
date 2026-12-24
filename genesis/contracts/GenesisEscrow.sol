// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/*
 * BLACK DEX GENESIS — DRAFT ONLY.
 * Requires legal approval, independent audit, verified Arbitrum oracle feeds,
 * fork tests and multisig deployment before production use.
 *
 * This contract escrows contributions and emits receipts. It does NOT create,
 * calculate or distribute revenue-sharing entitlements. Those belong in a
 * separate definitive agreement and, if automated, a separately audited module.
 */
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface IAggregatorV3 {
    function decimals() external view returns (uint8);
    function latestRoundData() external view returns (
        uint80 roundId, int256 answer, uint256 startedAt,
        uint256 updatedAt, uint80 answeredInRound
    );
}

contract GenesisEscrow is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum RoundState { APPLICATIONS_ONLY, OPEN, RELEASED, REFUNDING, CLOSED }

    struct AssetConfig {
        bool enabled;
        address priceFeed; // USD per asset; feed units/decimals must be verified
        uint32 maxFeedAge;
    }

    uint256 public constant EUR_VALUE_SCALE = 1e18;
    uint256 public immutable minContributionEur;
    uint256 public immutable fundingTargetEur;
    uint256 public immutable fundingCapEur;
    uint256 public immutable deadline;
    address public immutable eurUsdFeed; // USD per EUR
    uint32 public immutable eurUsdMaxAge;

    RoundState public state;
    bytes32 public immutable fundingConditionsHash;
    string public fundingConditionsURI;
    address public treasury;
    uint256 public totalAcceptedEur;
    bool public fundingConditionsApproved;

    mapping(address => AssetConfig) public assetConfig; // address(0) = ETH
    mapping(address => bool) public eligible;
    mapping(address => bool) private assetRegistered;
    address[] public supportedAssets;
    mapping(address => mapping(address => uint256)) public contributed; // participant => asset => amount
    mapping(address => uint256) public participantValueEur;
    mapping(address => mapping(address => bool)) public refundClaimed;

    event EligibilityUpdated(address indexed participant, bool eligible);
    event AssetConfigured(address indexed asset, address indexed feed, bool enabled);
    event RoundOpened(bytes32 indexed conditionsHash, string conditionsURI);
    event ContributionReceived(address indexed participant, address indexed asset, uint256 amount, uint256 valueEur);
    event FundingConditionsApproved(bytes32 indexed conditionsHash);
    event FundsReleased(address indexed treasury, uint256 totalAcceptedEur);
    event RefundModeStarted();
    event RefundClaimed(address indexed participant, address indexed asset, uint256 amount);
    event RoundClosed();

    modifier onlyOpen() {
        require(state == RoundState.OPEN, "Round not open");
        require(block.timestamp < deadline, "Round deadline passed");
        _;
    }

    constructor(
        address initialOwner,
        address treasury_,
        address eurUsdFeed_,
        uint32 eurUsdMaxAge_,
        uint256 minContributionEur_,
        uint256 fundingTargetEur_,
        uint256 fundingCapEur_,
        uint256 deadline_,
        bytes32 conditionsHash_,
        string memory conditionsURI_
    ) Ownable(initialOwner) {
        require(initialOwner != address(0) && treasury_ != address(0), "Zero address");
        require(eurUsdFeed_ != address(0), "Missing EUR/USD feed");
        require(minContributionEur_ > 0 && fundingTargetEur_ >= minContributionEur_, "Bad limits");
        require(fundingCapEur_ >= fundingTargetEur_, "Cap below target");
        require(deadline_ > block.timestamp, "Bad deadline");
        require(conditionsHash_ != bytes32(0), "Missing conditions hash");
        treasury = treasury_;
        eurUsdFeed = eurUsdFeed_;
        eurUsdMaxAge = eurUsdMaxAge_;
        minContributionEur = minContributionEur_;
        fundingTargetEur = fundingTargetEur_;
        fundingCapEur = fundingCapEur_;
        deadline = deadline_;
        fundingConditionsHash = conditionsHash_;
        fundingConditionsURI = conditionsURI_;
        state = RoundState.APPLICATIONS_ONLY;
    }

    function configureAsset(address asset, address feed, uint32 maxFeedAge, bool enabled) external onlyOwner {
        require(state == RoundState.APPLICATIONS_ONLY, "Configuration locked");
        require(asset != address(0), "Use zero address for ETH");
        require(feed != address(0) && maxFeedAge > 0, "Invalid feed config");
        assetConfig[asset] = AssetConfig(enabled, feed, maxFeedAge);
        if (!assetRegistered[asset]) {
            assetRegistered[asset] = true;
            supportedAssets.push(asset);
        }
        emit AssetConfigured(asset, feed, enabled);
    }

    function configureEthFeed(address feed, uint32 maxFeedAge, bool enabled) external onlyOwner {
        require(state == RoundState.APPLICATIONS_ONLY, "Configuration locked");
        require(feed != address(0) && maxFeedAge > 0, "Invalid feed config");
        assetConfig[address(0)] = AssetConfig(enabled, feed, maxFeedAge);
        emit AssetConfigured(address(0), feed, enabled);
    }

    function setEligible(address participant, bool allowed) external onlyOwner {
        require(participant != address(0), "Zero participant");
        eligible[participant] = allowed;
        emit EligibilityUpdated(participant, allowed);
    }

    function openRound() external onlyOwner {
        require(state == RoundState.APPLICATIONS_ONLY, "Invalid state");
        require(assetConfig[address(0)].enabled, "ETH feed not configured");
        require(supportedAssets.length >= 2, "USDC and USDT feeds not configured");
        state = RoundState.OPEN;
        emit RoundOpened(fundingConditionsHash, fundingConditionsURI);
    }

    function contributeToken(address token, uint256 amount) external nonReentrant onlyOpen {
        require(eligible[msg.sender], "Not approved");
        AssetConfig memory cfg = assetConfig[token];
        require(cfg.enabled, "Asset disabled");
        require(amount > 0, "Zero amount");
        uint256 valueEur = _valueInEur(token, amount, cfg);
        require(valueEur >= minContributionEur, "Below EUR minimum");
        require(totalAcceptedEur + valueEur <= fundingCapEur, "Funding cap reached");
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        contributed[msg.sender][token] += amount;
        participantValueEur[msg.sender] += valueEur;
        totalAcceptedEur += valueEur;
        emit ContributionReceived(msg.sender, token, amount, valueEur);
    }

    function contributeETH() external payable nonReentrant onlyOpen {
        require(eligible[msg.sender], "Not approved");
        require(assetConfig[address(0)].enabled, "ETH disabled");
        require(msg.value > 0, "Zero amount");
        uint256 valueEur = _valueInEur(address(0), msg.value, assetConfig[address(0)]);
        require(valueEur >= minContributionEur, "Below EUR minimum");
        require(totalAcceptedEur + valueEur <= fundingCapEur, "Funding cap reached");
        contributed[msg.sender][address(0)] += msg.value;
        participantValueEur[msg.sender] += valueEur;
        totalAcceptedEur += valueEur;
        emit ContributionReceived(msg.sender, address(0), msg.value, valueEur);
    }

    function approveFundingConditions() external onlyOwner {
        require(state == RoundState.OPEN, "Invalid state");
        require(totalAcceptedEur >= fundingTargetEur, "Funding target not met");
        fundingConditionsApproved = true;
        emit FundingConditionsApproved(fundingConditionsHash);
    }

    function releaseFunds() external onlyOwner nonReentrant {
        require(state == RoundState.OPEN, "Invalid state");
        require(block.timestamp < deadline, "Round deadline passed");
        require(totalAcceptedEur >= fundingTargetEur, "Funding target not met");
        require(fundingConditionsApproved, "Funding conditions not approved");
        state = RoundState.RELEASED;

        uint256 ethBalance = address(this).balance;
        if (ethBalance > 0) {
            (bool ok,) = payable(treasury).call{value: ethBalance}("");
            require(ok, "ETH transfer failed");
        }
        for (uint256 i; i < supportedAssets.length; ++i) {
            address asset = supportedAssets[i];
            uint256 balance = IERC20(asset).balanceOf(address(this));
            if (balance > 0) IERC20(asset).safeTransfer(treasury, balance);
        }
        emit FundsReleased(treasury, totalAcceptedEur);
    }

    function cancelRound() external onlyOwner {
        require(state == RoundState.OPEN || state == RoundState.APPLICATIONS_ONLY, "Invalid state");
        require(!fundingConditionsApproved, "Conditions already approved");
        state = RoundState.REFUNDING;
        emit RefundModeStarted();
    }

    function startRefundMode() external {
        require(state == RoundState.OPEN, "Invalid state");
        require(block.timestamp >= deadline, "Deadline not reached");
        require(!fundingConditionsApproved, "Funding conditions approved");
        state = RoundState.REFUNDING;
        emit RefundModeStarted();
    }

    function claimRefund(address[] calldata assets) external nonReentrant {
        require(state == RoundState.REFUNDING, "Refund mode inactive");
        for (uint256 i; i < assets.length; ++i) {
            address asset = assets[i];
            require(!refundClaimed[msg.sender][asset], "Asset already refunded");
            refundClaimed[msg.sender][asset] = true;
            uint256 amount = contributed[msg.sender][asset];
            if (amount == 0) continue;
            contributed[msg.sender][asset] = 0;
            if (asset == address(0)) {
                (bool ok,) = payable(msg.sender).call{value: amount}("");
                require(ok, "ETH refund failed");
            } else {
                IERC20(asset).safeTransfer(msg.sender, amount);
            }
            emit RefundClaimed(msg.sender, asset, amount);
        }
    }

    function closeRound() external onlyOwner {
        require(state == RoundState.RELEASED, "Only released rounds can close");
        state = RoundState.CLOSED;
        emit RoundClosed();
    }

    function _valueInEur(address asset, uint256 amount, AssetConfig memory cfg) internal view returns (uint256) {
        uint256 assetUsd = _readFeed(cfg.priceFeed, cfg.maxFeedAge);
        uint256 eurUsd = _readFeed(eurUsdFeed, eurUsdMaxAge);
        uint8 assetDecimals = asset == address(0) ? 18 : IERC20Metadata(asset).decimals();
        uint8 assetFeedDecimals = IAggregatorV3(cfg.priceFeed).decimals();
        uint8 eurFeedDecimals = IAggregatorV3(eurUsdFeed).decimals();
        require(assetDecimals <= 36 && assetFeedDecimals <= 18 && eurFeedDecimals <= 18, "Unsupported decimals");
        uint256 usdValueE18 = (amount * assetUsd * 1e18) / (10 ** assetDecimals) / (10 ** assetFeedDecimals);
        uint256 eurUsdE18 = (eurUsd * 1e18) / (10 ** eurFeedDecimals);
        return (usdValueE18 * 1e18) / eurUsdE18;
    }

    function _readFeed(address feed, uint32 maxAge) internal view returns (uint256) {
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) =
            IAggregatorV3(feed).latestRoundData();
        require(answer > 0 && updatedAt != 0, "Invalid oracle");
        require(answeredInRound >= roundId, "Incomplete oracle round");
        require(block.timestamp - updatedAt <= maxAge, "Stale oracle");
        return uint256(answer);
    }

    receive() external payable { revert("Use contributeETH"); }
}
