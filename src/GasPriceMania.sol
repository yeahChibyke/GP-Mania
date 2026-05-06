// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseHook} from "v4-hooks-public/src/base/BaseHook.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {SwapParams} from "v4-core/types/PoolOperation.sol";

/// @title GasPriceMania
/// @notice A Uniswap v4 hook that changes the LP fee on each swap based on the current transaction gas price.
/// @dev This is an educational dynamic-fee hook. It requires pools to opt into dynamic fees and returns
///      a per-swap fee override from `beforeSwap` instead of persisting the fee in PoolManager state.
contract GasPriceMania is BaseHook {
    using LPFeeLibrary for uint24;

    /// @notice Running average of observed `tx.gasprice` values.
    /// @dev Updated once in the constructor and again after every swap routed through this hook.
    uint128 public movingAverageGasPrice;

    /// @notice Number of gas-price observations included in `movingAverageGasPrice`.
    /// @dev Used as the denominator for the incremental average calculation.
    uint104 public movingAverageGasPriceCount;

    /// @notice Default LP fee, expressed in Uniswap v4 hundredths of a bip.
    /// @dev `7500` equals 0.75%. Dynamic branches derive their fees from this value.
    uint24 public constant BASE_FEE = 7500; // 0.75%

    /// @notice Thrown when a pool tries to initialize with a static LP fee.
    error GPM__MustUseDynamicFee();

    /// @param _poolManager The Uniswap v4 PoolManager that owns and calls this hook.
    constructor(IPoolManager _poolManager) BaseHook(_poolManager) {
        _updateMovingAverage();
    }

    /// @notice Declares which hook callbacks this contract implements.
    /// @dev The deployed hook address must include matching permission bits for these callbacks.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterAddLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    /// @dev Rejects non-dynamic-fee pools so `beforeSwap` fee overrides are valid for every swap.
    function _beforeInitialize(address, PoolKey calldata _key, uint160) internal pure override returns (bytes4) {
        if (!_key.fee.isDynamicFee()) revert GPM__MustUseDynamicFee();
        return this.beforeInitialize.selector;
    }

    /// @dev Computes the current fee and returns it with `OVERRIDE_FEE_FLAG`, telling v4 to use it for this swap only.
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        uint24 _fee = _getFee();

        // `updateDynamicLPFee` would persist a new pool fee. The override flag keeps this example scoped
        // to one swap, which makes the fee response easy to observe in tests.
        uint24 _feeWithFlag = _fee | LPFeeLibrary.OVERRIDE_FEE_FLAG;
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, _feeWithFlag);
    }

    /// @dev Records the transaction gas price after the swap has completed.
    function _afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        _updateMovingAverage();
        return (this.afterSwap.selector, 0);
    }

    /// @dev Adds the current transaction gas price to the running average.
    function _updateMovingAverage() internal {
        uint128 _gasPrice = uint128(tx.gasprice);

        // New Average = ((Old Average * # of Txns Tracked) + Current Gas Price) / (# of Txns Tracked + 1)
        movingAverageGasPrice =
            ((movingAverageGasPrice * movingAverageGasPriceCount) + _gasPrice) / (movingAverageGasPriceCount + 1);

        movingAverageGasPriceCount++;
    }

    /// @dev Returns the LP fee for the current transaction gas price.
    ///      High gas prices get a lower fee to offset expensive execution; low gas prices get a higher fee.
    function _getFee() internal view returns (uint24) {
        uint128 _gasPrice = uint128(tx.gasprice);

        // If gas is at least 150% of the moving average, cut the fee to 0.25%.
        if (_gasPrice >= (movingAverageGasPrice * 150) / 100) {
            return BASE_FEE / 3;
        }

        // If gas is at most 50% of the moving average, raise the fee to 1.5%.
        if (_gasPrice <= (movingAverageGasPrice * 50) / 100) {
            return BASE_FEE * 2;
        }

        return BASE_FEE;
    }
}
