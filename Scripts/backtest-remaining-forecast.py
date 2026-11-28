#!/usr/bin/env python3
"""Walk-forward evaluation. Optional private App Group JSON is read only."""

import argparse
import json
import random
import statistics
from pathlib import Path


def fit(points, half_life=None, minimum_hours=6, time_weighted=False):
    if len(points) < 8 or points[-1][0] - points[0][0] < minimum_hours:
        return None
    origin = points[-1][0]
    rows = [(t - origin, y, 2 ** ((t - origin) / half_life) if half_life else 1)
            for t, y in points]
    if time_weighted:
        rows = [(x, y, w * (points[min(i + 1, len(points) - 1)][0]
                            - points[max(0, i - 1)][0]))
                for i, (x, y, w) in enumerate(rows)]
    total = sum(w for _, _, w in rows)
    mx = sum(x * w for x, _, w in rows) / total
    my = sum(y * w for _, y, w in rows) / total
    slope = sum(w * (x - mx) * (y - my) for x, y, w in rows) / sum(
        w * (x - mx) ** 2 for x, _, w in rows)
    return -slope, my - slope * mx


def recent(points, hours):
    return [p for p in points if p[0] >= points[-1][0] - hours]


def continuous_tail(points):
    start = 0
    for i, ((t0, y0), (t1, y1)) in enumerate(zip(points, points[1:]), 1):
        if y0 is None or y1 is None or y1 >= y0 + 2 or t1 - t0 > 1:
            start = i
    return points[start:] if points[-1][1] is not None else []


def adaptive(points):
    short = recent(points, 6)
    duration = short[-1][0] - short[0][0]
    if len(short) < 8 or duration < 3:
        return None
    drop = short[0][1] - short[-1][1]
    if drop <= 1:
        return 0 if duration >= 5 else None
    if drop < 3 or sum(y1 < y0 for (_, y0), (_, y1) in zip(short, short[1:])) < 2:
        return None
    short_rate = drop / duration
    long = recent(points, 24)
    long_duration = long[-1][0] - long[0][0]
    if long_duration < duration + 3:
        return short_rate
    long_rate = max(0, (long[0][1] - long[-1][1]) / long_duration)
    changed = (abs(short_rate - long_rate) >= 0.5
               and max(short_rate, long_rate) >= 1.75 * min(short_rate, long_rate))
    weight = 0.9 if changed else 0.6
    return weight * short_rate + (1 - weight) * long_rate


METHODS = ("cycle OLS", "moving 12h OLS", "EW OLS (6h half-life)", "change-point OLS",
           "adaptive 6h/24h", "guarded EW 3h", "guarded EW 4h", "guarded EW 6h")


def guarded(points, half_life):
    points = recent(points, 48 if half_life == 6 else 24)
    if len(points) < 8 or points[-1][0] - points[0][0] < 3:
        return None
    short = recent(points, 6)
    values = [y for _, y in short]
    if short[-1][0] - short[0][0] >= 5 and max(values) - min(values) <= 1:
        return 0
    drops = [y0 - y1 for (_, y0), (_, y1) in zip(points, points[1:]) if y0 > y1]
    if points[0][1] - points[-1][1] < 3 or len(drops) < 2:
        return None
    return max(0, fit(points, half_life, 3, time_weighted=True)[0])


def estimate(method, points):
    if method == METHODS[0]:
        trend = fit([p for p in points if p[1] is not None])
        if trend is None:
            return None
        rate, fitted_now = trend
        if rate <= 0:
            return 0
        return points[-1][1] * rate / fitted_now if fitted_now > 0 else None
    tail = continuous_tail(points)
    if not tail:
        return None
    if method == "adaptive 6h/24h":
        return adaptive(tail)
    if method.startswith("guarded EW"):
        return guarded(tail, int(method[-2]))
    if method == METHODS[1]:
        trend = fit(recent(tail, 12))
    elif method == METHODS[2]:
        trend = fit(tail, 6)
    else:
        trial = recent(tail, 16)
        trend = fit(trial)
        # Eligible splits require six observed hours on either side.
        splits = []
        for i in range(8, len(trial) - 7):
            left, right = fit(trial[:i]), fit(trial[i:])
            if left and right:
                t = trial[i][0]
                x = [p for p in trial if p[0] < t]
                z = trial[i:]
                lr, la = left
                rr, ra = right
                if abs(lr - rr) >= 0.5 and abs(lr - rr) >= 0.5 * max(lr, rr):
                    loss = sum((y - (la - lr * (u - x[-1][0]))) ** 2 for u, y in x)
                    loss += sum((y - (ra - rr * (u - z[-1][0]))) ** 2 for u, y in z)
                    splits.append((loss, right))
        if splits and trend:
            rate, level = trend
            baseline_loss = sum((y - (level - rate * (t - trial[-1][0]))) ** 2 for t, y in trial)
            loss, candidate = min(splits)
            if loss < 0.5 * baseline_loss:
                trend = candidate
    return max(0, trend[0]) if trend is not None else None


def synthetic(seed, name):
    rng = random.Random(seed)
    t, raw = 0.0, 100.0
    points = [(t, round(raw))]
    zero = None
    targets = {"+40%": 1.4, "step": 3, "stop": 0}
    while t < 60:
        dt = rng.uniform(0.21, 0.32)
        end = t + dt
        if name in targets:
            before = max(0, min(end, 32) - t)
            consumed = before + (dt - before) * targets[name]
        elif name == "bursts":
            # Variable 15-minute work bursts interspersed with observed idle.
            consumed = rng.uniform(1, 5) if rng.random() < 0.12 else 0
        else:
            consumed = 0.8 * dt
        if zero is None and consumed > 0 and raw <= consumed:
            zero = t + dt * raw / consumed
        raw = max(0, raw - consumed)
        t = end
        if name != "gaps" or not (15 < t < 18):
            points.append((t, round(raw)))
    return points, zero


def score(cycles, change=None, truth_rate=None, zeroes=None):
    states = {method: {k: [] for k in ("error", "common", "jitter", "rates", "etaError")} for method in METHODS}
    opportunities = 0
    for cycle_index, points in enumerate(cycles):
        last = {}
        for i, (t, value) in enumerate(points):
            if i == 0 or value is None or value == 0:
                continue
            target = next((p for p in points[i + 1:] if p[0] >= t + 6), None)
            if not target or target[0] > t + 6.6 or target[1] is None:
                continue
            # Future data is used only for scoring, after the input prefix is fixed.
            rates = {m: estimate(m, points[:i + 1]) for m in METHODS}
            common = all(r is not None for r in rates.values())
            opportunities += 1
            for method, rate in rates.items():
                result = states[method]
                if rate is None:
                    last.pop(method, None)
                    if change is not None and t >= change:
                        result["rates"].append((cycle_index, t, None))
                    continue
                error = abs(max(0, value - rate * (target[0] - t)) - target[1])
                result["error"].append(error)
                if common:
                    result["common"].append(error)
                if method in last and t - last[method][0] <= 0.6:
                    result["jitter"].append(abs(rate - last[method][1]))
                last[method] = (t, rate)
                if change is not None and t >= change:
                    result["rates"].append((cycle_index, t, rate))
                zero = zeroes[cycle_index] if zeroes else None
                if zero is not None and t < zero:
                    eta = min(points[-1][0], t + value / rate) if rate else points[-1][0]
                    result["etaError"].append(abs(eta - zero))
    mean = lambda seq: round(statistics.mean(seq), 2) if seq else None
    output = {}
    for method, result in states.items():
        latency = []
        if truth_rate is not None:
            tolerance = max(0.2, truth_rate * 0.2)
            for i in range(len(cycles)):
                rates = [(t, rate) for k, t, rate in result["rates"] if k == i]
                latency.append(next((a[0] - change for a, b, c in zip(rates, rates[1:], rates[2:])
                                     if all(r is not None and abs(r - truth_rate) <= tolerance
                                            for _, r in (a, b, c))), None))
        output[method] = dict(n=len(result["error"]), mae=mean(result["error"]),
                              common_mae=mean(result["common"]), common_n=len(result["common"]),
                              jitter=mean(result["jitter"]), eta_mae=mean(result["etaError"]),
                              settle_h=mean([x for x in latency if x is not None]),
                              settled=sum(x is not None for x in latency))
    return dict(opportunities=opportunities, methods=output)


def observed(path):
    source = json.loads(path.read_text())["samples"]
    points = [(s["capturedAt"] / 3600, s.get("weeklyRemainingPercent")) for s in source]
    cycles = [[]]
    for point in points:
        if point[1] is None:
            if cycles[-1]:
                cycles.append([])
            continue
        if cycles[-1] and (point[1] >= cycles[-1][-1][1] + 2 or point[0] - cycles[-1][-1][0] > 1):
            cycles.append([])
        cycles[-1].append(point)
    return dict(points=len(points), episodes=[len(c) for c in cycles],
                **score([c for c in cycles if c]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", type=Path)
    parser.add_argument("--seeds", type=int, default=12)
    parser.add_argument("--seed-start", type=int, default=7000)
    args = parser.parse_args()
    cases = {}
    for name, rate in [("steady", None), ("+40%", 1.4), ("step", 3), ("stop", 0),
                       ("bursts", None), ("gaps", None)]:
        runs = [synthetic(args.seed_start + i, name) for i in range(args.seeds)]
        cases[name] = score([p for p, _ in runs], 32 if rate is not None else None,
                            rate, [zero for _, zero in runs])
    print(json.dumps(dict(synthetic=cases, observed=observed(args.history) if args.history else None), indent=2))


if __name__ == "__main__":
    main()
