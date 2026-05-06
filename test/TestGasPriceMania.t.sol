// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency, CurrencyLibrary} from "v4-core/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {GasPriceMania} from "../src/GasPriceMania.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {SwapParams, ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";

/// @notice Integration tests for the GasPriceMania dynamic-fee hook.
/// @dev Uses Uniswap v4 test utilities to deploy a real PoolManager and route swaps through the hook.
contract TestGasPriceMania is Test, Deployers {
    GasPriceMania gpm;

    /// @notice Deploys a dynamic-fee v4 pool backed by the GasPriceMania hook.
    function setUp() public {
        // Deploy core v4 test infrastructure: PoolManager plus liquidity and swap routers.
        deployFreshManagerAndRouters();

        // Deploy two mock currencies and approve the routers used by the test harness.
        deployMintAndApprove2Currencies();

        // v4 hooks encode callback permissions in the hook address. This address has the exact bits
        // required by GasPriceMania: beforeInitialize, beforeSwap, and afterSwap.
        address gpmAddr =
            address(uint160(Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG));

        // Seed the moving average at 10 gwei during construction.
        vm.txGasPrice(10 gwei);
        deployCodeTo("GasPriceMania.sol", abi.encode(manager), gpmAddr);
        gpm = GasPriceMania(gpmAddr);

        // The pool must use DYNAMIC_FEE_FLAG; otherwise the hook rejects initialization.
        (key,) = initPool(
            currency0,
            currency1,
            gpm,
            LPFeeLibrary.DYNAMIC_FEE_FLAG, // Set the `DYNAMIC_FEE_FLAG` in place of specifying a fixed fee
            SQRT_PRICE_1_1
        );

        // Provide enough concentrated liquidity around the 1:1 starting price for small test swaps.
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({tickLower: -60, tickUpper: 60, liquidityDelta: 100 ether, salt: bytes32(0)}),
            ZERO_BYTES
        );
    }

    /// @notice Proves the hook selects higher, base, and lower LP fees as gas price moves around the average.
    /// @dev The test compares swap output amounts because lower LP fees should return more output for
    ///      the same exact-input swap, all else equal.
    function test_feeUpdatesWithGasPrice() public {
        // Exact-input, token0-for-token1 swap. Each scenario reuses the same amount and price limit
        // so output changes come from the fee branch selected by `tx.gasprice`.
        PoolSwapTest.TestSettings memory testSettings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        SwapParams memory params = SwapParams({
            zeroForOne: true, amountSpecified: -0.00001 ether, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });

        // Current gas price is 10 gwei
        // Moving average should also be 10
        uint128 gasPrice = uint128(tx.gasprice);
        uint128 movingAverageGasPrice = gpm.movingAverageGasPrice();
        uint104 movingAverageGasPriceCount = gpm.movingAverageGasPriceCount();
        assertEq(gasPrice, 10 gwei);
        assertEq(movingAverageGasPrice, 10 gwei);
        assertEq(movingAverageGasPriceCount, 1);

        // BASE_FEE is 0.75%, with thresholds:
        // - Gas >= 150% of average: fee = BASE_FEE / 3 (0.25%)
        // - Gas <= 50% of average: fee = BASE_FEE * 2 (1.5%)
        // - Otherwise: fee = BASE_FEE (0.75%)

        // Scenario 1: Swap at 10 gwei (100% of average = within normal range)
        // Expected fee: BASE_FEE (0.75%)
        uint256 balanceOfToken1Before = currency1.balanceOfSelf();
        swapRouter.swap(key, params, testSettings, ZERO_BYTES);
        uint256 balanceOfToken1After = currency1.balanceOfSelf();
        uint256 outputFromBaseFeeSwap = balanceOfToken1After - balanceOfToken1Before;

        assertGt(balanceOfToken1After, balanceOfToken1Before);

        // Moving average stays at 10 gwei, count increments
        movingAverageGasPrice = gpm.movingAverageGasPrice();
        movingAverageGasPriceCount = gpm.movingAverageGasPriceCount();
        assertEq(movingAverageGasPrice, 10 gwei);
        assertEq(movingAverageGasPriceCount, 2);

        // Scenario 2: Swap at 4 gwei (40% of average = below 50% threshold)
        // Expected fee: BASE_FEE * 2 (1.5%)
        vm.txGasPrice(4 gwei);
        balanceOfToken1Before = currency1.balanceOfSelf();
        swapRouter.swap(key, params, testSettings, ZERO_BYTES);
        balanceOfToken1After = currency1.balanceOfSelf();

        uint256 outputFromDoubledFeeSwap = balanceOfToken1After - balanceOfToken1Before;

        assertGt(balanceOfToken1After, balanceOfToken1Before);

        // Moving average should now be (10 + 10 + 4) / 3 = 8 Gwei
        movingAverageGasPrice = gpm.movingAverageGasPrice();
        movingAverageGasPriceCount = gpm.movingAverageGasPriceCount();
        assertEq(movingAverageGasPrice, 8 gwei);
        assertEq(movingAverageGasPriceCount, 3);

        // Scenario 3: Swap at 12 gwei (150% of 8 gwei average = at threshold)
        // Expected fee: BASE_FEE / 3 (0.25%)
        vm.txGasPrice(12 gwei);
        balanceOfToken1Before = currency1.balanceOfSelf();
        swapRouter.swap(key, params, testSettings, ZERO_BYTES);
        balanceOfToken1After = currency1.balanceOfSelf();

        uint256 outputFromSlashedFeeSwap = balanceOfToken1After - balanceOfToken1Before;

        assertGt(balanceOfToken1After, balanceOfToken1Before);

        // Moving average should now be (10 + 10 + 4 + 12) / 4 = 9 Gwei
        movingAverageGasPrice = gpm.movingAverageGasPrice();
        movingAverageGasPriceCount = gpm.movingAverageGasPriceCount();
        assertEq(movingAverageGasPrice, 9 gwei);
        assertEq(movingAverageGasPriceCount, 4);

        // Verify fee hierarchy: lower fees yield higher exact-input output amounts.
        console2.log("Base Fee Output (0.75%)", outputFromBaseFeeSwap);
        console2.log("Doubled Fee Output (1.5%)", outputFromDoubledFeeSwap);
        console2.log("Slashed Fee Output (0.25%)", outputFromSlashedFeeSwap);

        assertGt(outputFromSlashedFeeSwap, outputFromBaseFeeSwap);
        assertGt(outputFromBaseFeeSwap, outputFromDoubledFeeSwap);
    }
}
