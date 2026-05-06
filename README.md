# GasPriceMania

GasPriceMania is a small Uniswap v4 hook built to explore dynamic LP fees. The hook changes the fee on each swap by comparing the current transaction gas price to a running average of gas prices seen by the hook.

## How It Works

- Pools must be initialized with `LPFeeLibrary.DYNAMIC_FEE_FLAG`.
- `beforeSwap` returns a per-swap LP fee override using `LPFeeLibrary.OVERRIDE_FEE_FLAG`.
- `afterSwap` records the current `tx.gasprice` into a moving average.
- Gas at or above 150% of the moving average uses a 0.25% fee.
- Gas at or below 50% of the moving average uses a 1.5% fee.
- Gas between those thresholds uses the 0.75% base fee.

This is an educational implementation, not production fee logic. It intentionally uses a simple running average so the dynamic-fee behavior is easy to inspect in tests.

## Test

```sh
forge test
```

The main test deploys a real v4 `PoolManager`, initializes a dynamic-fee pool with the hook, performs swaps at different mocked gas prices, and compares output amounts to confirm that lower fees produce higher swap output.
