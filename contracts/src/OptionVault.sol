// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title OptionVault — European covered call/put options
contract OptionVault {
    enum OptionType { Call, Put }
    enum State { Active, Exercised, Expired }

    struct Option {
        address writer;
        address buyer;
        OptionType optType;
        uint256 strikePrice;  // 1e18
        uint256 premium;
        uint256 collateral;
        uint256 expiry;
        State state;
    }

    address public owner;
    uint256 public price;  // current price, 1e18
    uint256 public optionCount;
    mapping(uint256 => Option) public options;
    uint256 public protocolFeeBps; // max 500 = 5%
    uint256 public collectedFees;

    event OptionWritten(uint256 indexed id, address indexed writer, OptionType optType, uint256 strike, uint256 premium, uint256 expiry);
    event OptionBought(uint256 indexed id, address indexed buyer);
    event OptionExercised(uint256 indexed id, uint256 payout);
    event OptionExpired(uint256 indexed id);
    event PriceSet(uint256 price);

    modifier onlyOwner() { require(msg.sender == owner, "not owner"); _; }

    constructor(uint256 _price, uint256 _feeBps) {
        require(_price > 0, "zero price");
        require(_feeBps <= 500, "fee too high");
        owner = msg.sender;
        price = _price;
        protocolFeeBps = _feeBps;
    }

    /// @notice Write a covered option (collateral locked)
    function writeOption(OptionType _type, uint256 _strike, uint256 _premium, uint256 _duration) external payable returns (uint256 id) {
        require(_strike > 0, "zero strike");
        require(_premium > 0, "zero premium");
        require(_duration >= 1 hours, "too short");
        require(msg.value > 0, "zero collateral");

        id = optionCount++;
        options[id] = Option(
            msg.sender, address(0), _type, _strike, _premium,
            msg.value, block.timestamp + _duration, State.Active
        );
        emit OptionWritten(id, msg.sender, _type, _strike, _premium, block.timestamp + _duration);
    }

    /// @notice Buy an option by paying the premium
    function buyOption(uint256 _id) external payable {
        Option storage o = options[_id];
        require(o.writer != address(0), "no option");
        require(o.buyer == address(0), "already bought");
        require(o.state == State.Active, "not active");
        require(block.timestamp < o.expiry, "expired");
        require(msg.sender != o.writer, "self buy");
        require(msg.value == o.premium, "wrong premium");

        o.buyer = msg.sender;
        uint256 fee = (o.premium * protocolFeeBps) / 10000;
        collectedFees += fee;
        uint256 writerPayout = o.premium - fee;
        (bool ok,) = o.writer.call{value: writerPayout}("");
        require(ok, "premium failed");

        emit OptionBought(_id, msg.sender);
    }

    /// @notice Exercise at expiry (European style)
    function exercise(uint256 _id) external {
        Option storage o = options[_id];
        require(o.buyer == msg.sender, "not buyer");
        require(o.state == State.Active, "not active");
        require(block.timestamp >= o.expiry, "not expired");

        o.state = State.Exercised;
        uint256 payout = _calcPayout(o);

        if (payout > 0) {
            if (payout > o.collateral) payout = o.collateral;
            uint256 writerReturn = o.collateral - payout;
            (bool ok1,) = o.buyer.call{value: payout}("");
            require(ok1, "payout failed");
            if (writerReturn > 0) {
                (bool ok2,) = o.writer.call{value: writerReturn}("");
                require(ok2, "return failed");
            }
        } else {
            (bool ok,) = o.writer.call{value: o.collateral}("");
            require(ok, "return failed");
        }

        emit OptionExercised(_id, payout);
    }

    /// @notice Expire unsold or OTM options — writer reclaims collateral
    function expire(uint256 _id) external {
        Option storage o = options[_id];
        require(o.writer != address(0), "no option");
        require(o.state == State.Active, "not active");
        require(block.timestamp >= o.expiry, "not expired");

        o.state = State.Expired;
        (bool ok,) = o.writer.call{value: o.collateral}("");
        require(ok, "return failed");
        emit OptionExpired(_id);
    }

    function setPrice(uint256 _p) external onlyOwner {
        require(_p > 0, "zero");
        price = _p;
        emit PriceSet(_p);
    }

    function collectFees() external onlyOwner {
        uint256 f = collectedFees;
        require(f > 0, "no fees");
        collectedFees = 0;
        (bool ok,) = owner.call{value: f}("");
        require(ok, "transfer failed");
    }

    function _calcPayout(Option storage o) internal view returns (uint256) {
        if (o.optType == OptionType.Call) {
            if (price <= o.strikePrice) return 0;
            return (o.collateral * (price - o.strikePrice)) / price;
        } else {
            if (price >= o.strikePrice) return 0;
            return (o.collateral * (o.strikePrice - price)) / o.strikePrice;
        }
    }

    function isITM(uint256 _id) external view returns (bool) {
        Option storage o = options[_id];
        if (o.optType == OptionType.Call) return price > o.strikePrice;
        return price < o.strikePrice;
    }

    receive() external payable {}
}
