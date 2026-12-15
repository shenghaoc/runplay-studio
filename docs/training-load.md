# Heart-Rate Training Load

RunPlay Studio computes a training load for each workout. From these loads it
computes a library-wide fitness/fatigue/form model. All computation runs
locally; nothing leaves this Mac. This page explains what the numbers are,
where they come from, and where they stop being trustworthy.

**This is not medical guidance.** These are arithmetic models over recorded
heart-rate data. They know nothing about your health, and they are no
substitute for a coach or a clinician.

## Per-workout load: Banister TRIMP

The canonical load is Banister's TRIMP in its exponential form. It is summed
over the workout's recorded heart-rate intervals:

```text
TRIMP = Σ  minutes × HRreserve × y · e^(k × HRreserve)
HRreserve = (HR − resting) / (max − resting), clamped to [0, 1]
```

Each interval's heart rate is the mean of its two endpoint samples. An
interval exists only between adjacent points inside one route segment, so a
recording gap or a pause never contributes weight. This matches the
active-time policy that the app uses everywhere else. An interval with a
missing heart rate on either endpoint counts toward coverage but adds no load.
The computation is a single `RunPlayEngine` pass over the whole workout.

### The coefficient set

The two published coefficient pairs come from male and female study cohorts:
`y = 0.64, k = 1.92` and `y = 0.86, k = 1.67`. Settings offers the choice but
does not require it. The choice scales the magnitude of your loads more than
their shape. Thus fitness, fatigue, and form *trends* are largely unaffected
if you pick the "wrong" one. Absolute TRIMP values are comparable only within
one coefficient set.

### Zones

The secondary display puts the same intervals into five zones by heart rate.
The default bounds are 60, 70, 80, and 90 percent of maximum heart rate
(zone 1 unbounded low). You can enter custom ascending bounds in Settings.
Zone time exists only for measured loads, because zone minutes without a
strap would be invented data.

Custom zones take five ascending lower bounds in bpm. Partial, malformed, or
non-ascending input keeps the saved zones.

## Measured or estimated

A run counts as **measured** when valid heart-rate time covers at least
300 seconds *and* at least half of the workout's covered active time.
Below either floor, the load is an **estimate** from pace and duration:

- Average pace maps onto an assumed heart-rate reserve. The bands go from 0.30
  (under 6 km/h) to a hard cap of 0.75 (above 14 km/h).
- If pace is also not usable, a duration-only floor of 0.50 applies.

The estimator is deliberately conservative: the cap understates a hard
strapless effort and does not inflate it. Every estimate is labelled
"Estimated" wherever it appears. The snapshot stores the assumed reserve and
the basis (pace/duration or duration-only), so the disclosure is exact.

## The athlete profile

Nothing in the profile is required. Blank fields are derived:

- **Maximum heart rate**: a measured value always wins. Otherwise the app uses
  the Tanaka estimate `208 − 0.7 × age` from birth year. Otherwise it uses a
  population default of 185 bpm. The app discloses which path produced the
  value.
- **Resting heart rate**: the entered value, else a 60 bpm population default.
- **Zones**: custom bounds, else the default percentages above.

The profile is stored as local JSON beside your library.

Settings edits the profile as a draft. Only **Update Profile** saves it. While
the draft differs from the saved profile, Settings shows "The profile shown
above is not saved yet."

### Stale loads

Every stored load records the profile it was computed with and the version
of the derivation rules it used. A snapshot is stale when that profile differs
from the current one, or when a later rule version derives that profile's
inputs differently. The same rule covers a load that was never computed. A
rule change marks stale only the loads it affects: version 1 stopped feeding a
birth year outside 1901 to the current year to the age estimate, so a load
computed before it for a profile with such a year recomputes once, and every
other stored load stays current. A profile change never starts silent
background work. Settings shows how many runs would be recomputed, and
"Recompute Training Loads" runs the same resumable, cancellable pass as the
one-time backfill.

## Fitness, fatigue, and form

The library model is the standard first-order daily recursion over the loads
of the scoped workouts:

```text
CTL_d = CTL_{d−1} + (load_d − CTL_{d−1}) / τ_fitness      (default 42 days)
ATL_d = ATL_{d−1} + (load_d − ATL_{d−1}) / τ_fatigue      (default 7 days)
Form_d = CTL_d − ATL_d
```

CTL (fitness) is the chronic training load, and ATL (fatigue) is the acute
training load. Form is their same-day difference. Positive form means the
modeled fitness background exceeds recent strain. You can adjust the time
constants in the Trends chart. They are presentation preferences and never
rewrite stored data.

### Estimated loads stay out of the model by default

A fitness/fatigue curve has meaning only if its inputs are comparable.
Estimated loads are invented values. They are conservative, but invented. If
the model included them by default, they would bias the curve downward and
understate fatigue. That is the direction that matters to someone in
training. So the model does not include them by default:

- Estimated runs show lighter bars on the daily-load chart, with clear
  labels. They are informative on their own.
- Days whose runs have no heart rate are marked as non-contributing.
  Zero contribution is not the same as a rest day, and the hover readout and
  spoken summaries say which is which.
- The chart discloses heart-rate coverage (measured days ÷ days with runs)
  for the displayed window, so the trustworthiness of the curve is visible.
- People who mostly run without a strap can opt in on the Trends chart. The
  caveat is stated there and in Settings, not only here.

### What an unknown-load day does to the model, and which way it lies

This is the model's sharpest edge, so this section states it plainly.

A day whose runs carry no usable heart rate has **no load the model can
use**. The recursion still runs for that day, with `load_d = 0`. In
arithmetic, that is identical to a rest day, but it is not the same thing. A
rest day is a *measured* zero: you did not run, and the library has no
workout record for it. An unknown-load day is an *unmeasured* one: you did
run, the library has the workout, and only the heart rate is missing. The app
can tell the two apart; the recursion cannot.

The error this produces has a direction, and it is the unhelpful one:

- Fitness (CTL) **decays** across the stretch, as if the training did not
  happen. You read as less fit than you are.
- Fatigue (ATL) decays faster, because its time constant is shorter. You
  read as fresher than you are.
- Form is fitness minus fatigue, so it **rises**. That reading says
  "you are rested, go hard" exactly when the app knows least about your
  training.

In short: **a stretch of strapless running reads as lost fitness and gained
freshness.** If you train by form, this error supports a hard-session
decision instead of a cautious one.

Two things reduce the effect, but neither removes it:

- The Trends chart **shades** the span behind the fitness, fatigue, and
  form lines. The values are unchanged. The shading marks them as values that
  rest on input nobody recorded. The shading does not depend on the
  estimated-load opt-in. An invented value in place of a missing measurement
  does not make the day measured.
- The heart-rate coverage percentage tells you how much of the window the
  curve is built on.

A shaded span merges consecutive unknown-load days. A heart-rate day or a rest
day between two unknown-load days ends the span. A single unknown-load day
still covers a full day of chart width.

The bias also continues after the span. When heart rate returns, the model is
correct again day by day. But it restarts from a state that the gap pushed
down. Recovery takes on the order of the time constant: 42 days for fitness,
7 for fatigue. A shaded fortnight is not a fortnight of doubt; it is a
fortnight of doubt plus a tail.

The honest fix is to wear the strap, not to build a better estimator.

## Limits

- Unknown-load days decay the model as if you had rested, and the effect
  continues after the gap. The chart shades those spans; see above.
- TRIMP is one approximately linear summary of a nonlinear system. Two
  runs that differ greatly can share a value.
- The model knows only the runs in this library and this scope. It cannot
  see cycling, skiing, or anything you did before your first import.
- Time constants are conventions, not measurements of you. 42/7 is the
  literature default, not a personal truth.
- A heart-rate reserve built on estimated maximums inherits the errors of
  those estimates. To improve it, enter a measured maximum and resting value.

## Where things live

| Concern | Where |
| --- | --- |
| Interval TRIMP + zone buckets | `RunPlayEngine`, one summary-only bulk call per measured pass |
| Interval construction, measured/estimated policy, estimator | `RunPlayCore` `TrainingLoadCalculator` |
| Profile derivation + persistence | `AthleteProfile`, `FileAthleteProfileStore` |
| Daily rollup + CTL/ATL/TSB | `TrainingLoadRollup` (Swift, per-day scalar work) |
| Chart, preferences, disclosures | Trends workspace |
| Profile editing + recompute | Settings (⌘,) |
