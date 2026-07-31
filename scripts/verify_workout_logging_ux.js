#!/usr/bin/env node

const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..");
const nativeSurfacePath = path.join(root, "ios/BechtelFitness/BechtelFitness/WorkoutNativeSurfaces.swift");
const source = fs.readFileSync(nativeSurfacePath, "utf8");

function assert(condition, message) {
  if (!condition) {
    console.error(`Workout logging UX verification failed: ${message}`);
    process.exit(1);
  }
}

assert(source.includes("@State private var warmupSetLogs"), "warm-up actual logs must be stored separately from prescribed warm-up steps");
assert(source.includes("private func updateWarmupLog"), "warm-up weight/reps must be editable without changing prescribed workout data");
assert(source.includes("Prescribed") && source.includes("Actual warm-up weight"), "warm-up UI must distinguish prescribed values from actual logged values");
assert(source.includes("Logged \\(formatWholeNumber(actual.weight)) lb x \\(actual.reps)"), "completed set rows must display actual logged weight and reps");
assert(source.includes("@State private var restEndsAt"), "rest timer must use an end timestamp as source of truth");
assert(source.includes("ceil(restEndsAt.timeIntervalSinceNow)"), "remaining rest must be derived from current time and restEndsAt");
assert(!source.includes("remainingRest = max(0, remainingRest - 1)"), "rest timer must not drift by decrementing in-memory state");
assert(source.includes("restDurationOverride"), "rest duration must be user-configurable without changing default prescription logic");
assert(source.includes("WorkoutLiveActivityManager"), "native live activity state must be updated for lock screen visibility where supported");

console.log("Workout logging UX verification passed.");
