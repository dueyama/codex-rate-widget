# Weekly remaining-capacity forecast

## Evidence and scope

The [OpenAI pricing guide](https://learn.chatgpt.com/docs/pricing#included-usage) says allowance consumption depends on the model and task and describes the five-hour and weekly limits. On November 26, 2026, an OpenAI lead [announced a launch metering correction for GPT‑6.2 Astra and Sol](https://x.com/thsottiaux/status/2125784147889393806). The original post returned HTTP 403 during this review. [Contemporaneous reporting reproduces the announcement](https://www.techradar.com/ai-platforms-assistants/chatgpt/weve-fixed-this-now-so-the-same-work-will-use-more-of-your-plans-usage-allowance-openai-admits-it-made-a-mistake-when-launching-gpt-6-2-and-now-paying-chatgpt-users-could-hit-their-usage-limits-up-to-40-percent-faster), including that prior use would not be charged retroactively. The pricing guide and [official changelog](https://learn.chatgpt.com/docs/changelog) did not establish the effective instant for this account. The forecast uses observations and has no announcement date or model multiplier.

The old code fits one unweighted line from the inferred cycle start. A sustained change within the cycle can therefore take longer to affect the estimate. Remaining percentages alone cannot identify a policy change, a change in model mix, or the kind of reset.

## Adopted calculation

Use the newest contiguous part of the current weekly window, limited to the last 48 hours. The current official reset and seven-day duration bound the window. In new observations, a differing official reset timestamp terminates the fit history. In any observations, an upward jump of at least two percentage points, a missing weekly value, or a gap longer than one hour terminates it. A one-point fluctuation can remain in the data. The chart retains all observations under its existing retention policy. The optional `weeklyResetsAt` field is additive and old JSON continues to decode.

For sample $i$, let $t_i$ be elapsed seconds relative to the last observation, $y_i$ its remaining percentage, and $d_i$ half the time from the preceding to the following observation. At an endpoint, use half the time to the sole neighbor. Fit a line with weights $w_i=d_i 2^{t_i/(6\,\mathrm{h})}$. The time factor keeps tightly grouped samples from receiving undue weight. The weighted slope is

$$
b=\frac{\sum_i w_i (t_i-\bar t_w)(y_i-\bar y_w)}
        {\sum_i w_i(t_i-\bar t_w)^2}.
$$

When $b<0$, extrapolate from the **latest reported remaining percentage** $R$, with time to zero $R/(-b)$. Estimate time using observed decreases and flat intervals together. Unobserved gaps are not treated as idle. Once the recent six-hour window has at least five observed hours within a one-point range, show “no recent decline”. A drop below the three-point net threshold, fewer than two downward steps, or a snapshot/history mismatch yields “uncertain”. Fewer than eight samples, less than three observed hours, or a stale latest history sample yields “collecting data”. The advisory appears only under the existing weekly ten-point pace warning. A projected zero at or beyond the official reset is rendered as “after reset”.

The five-hour window keeps its optional observed balance and history. A weekly three-hour warm-up consumes too much of a five-hour window, and 15-minute sampling gives only about 20 opportunities per full window. A short-window forecast would need separate calibration and direct five-hour validation, especially around resets or brief high-intensity sessions.

## Backtest

Run from the project root with Python 3 and no third-party dependencies:

```sh
python3 Scripts/backtest-remaining-forecast.py --seed-start 9000
python3 Scripts/backtest-remaining-forecast.py --seed-start 9000 --history "$RATE_HISTORY_JSON"
```

The optional path points to the local remaining-history JSON and is opened read-only. The comparison uses the old fitted intercept and six-hour warm-up. For legacy files without historical reset timestamps, uninterrupted observed episodes approximate cycle boundaries. At each origin the fit uses only that origin and earlier samples. Future observations are used only to evaluate outcomes within the same episode. The score compares remaining balance about six hours later (first observation in 6–6.6 h, using exact elapsed time). It reports mean absolute error (MAE), eligible coverage, and mean absolute change in estimated drain rate between consecutive available forecasts. Flat classifications count as a zero-rate forecast for this analysis. The pace-warning UI gate is omitted when scoring the models.

Development scenarios used seeds 7000–7011. The table uses the separate seeds 9000–9011, with reports quantized to integer points and irregular 12.6–19.2-minute sampling. One scenario adds a three-hour gap. Forecast error and jitter are computed across origins, which overlap in time and are not independent trials.

| Method | Stable MAE | +40% rate MAE | 3× rate MAE | Stop MAE | Bursts MAE |
| --- | ---: | ---: | ---: | ---: | ---: |
| Full-cycle OLS (old) | 0.16 | 1.33 | 5.92 | 3.03 | 4.23 |
| Moving 12 h OLS | 0.17 | 0.68 | 2.45 | 1.25 | 5.12 |
| Exponential OLS, half-life 6 h | 0.17 | 0.94 | 3.92 | 2.18 | 4.42 |
| Change-point OLS | 0.17 | 0.75 | 1.93 | 0.96 | 5.66 |
| Adaptive 6 h / 24 h blend | 0.36 | 0.75 | 2.17 | 0.90 | 5.64 |
| **Adopted, exponential OLS + guards** | **0.17** | **0.90** | **3.72** | **0.98** | **4.86** |

MAE values are percentage points. In the burst scenarios, consecutive rate estimates moved by an average of 0.04 pts/h with the adopted model, compared with 0.10 for the blend and 0.02 for the old model. In the gap scenario, the old and new forecasts had MAE 0.16 and 0.18, with 1,915 and 1,889 usable rates, respectively.

After the sustained +40%, 3×, and stop events, the selected method reached three consecutive forecasts within 20% of the new rate (minimum tolerance 0.2 pts/h) in 8.47, 18.98, and 4.55 hours on average, respectively, for all 12 runs each. The old fit reached none during the evaluable follow-up. The adaptive blend was faster (2.49, 4.71, 4.55 h), with greater jitter. In the synthetic 3× case with known exhaustion, absolute error for exhaustion time, capped at the 60-hour observation horizon, was 5.42 h old and 4.78 h new.

## Choice and limitations

The six-hour half-life was chosen to temper variation under bursts while responding to sustained changes and withholding precise estimates during ambiguous periods. A quiet or irregular week may favor the smoother full-cycle fit on average error. The comparative results above are from the synthetic runs.

Fitting uses a bounded local time series, with one sort and linear passes over the selected samples. There are no dependencies or training jobs. A future working pattern, change in model mix, or long idle interval cannot be predicted from remaining capacity alone. Reset timestamps reliably separate tagged periods when the service reports changes, but an older history with absent timestamps and no visible jump can still mix regimes. Integer quantization can mask low-rate use or produce an apparent plateau. Future validation should retain aggregate errors over several independent cycles, including true exhaustion and five-hour observations when available. The display supplies no statistical confidence interval.

The verification suite builds the app and widget and exercises compatibility with legacy history, reset and gap handling, slowdowns, acceleration, and exclusion of future observations.
