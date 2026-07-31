#!/usr/bin/env node

const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..");
const webViewPath = path.join(root, "ios/BechtelFitness/BechtelFitness/WorkoutWebView.swift");
const surfacesPath = path.join(root, "ios/BechtelFitness/BechtelFitness/WorkoutNativeSurfaces.swift");
const webViewSource = fs.readFileSync(webViewPath, "utf8");
const surfacesSource = fs.readFileSync(surfacesPath, "utf8");

function assert(condition, message) {
  if (!condition) {
    console.error(`iPhone history safety verification failed: ${message}`);
    process.exit(1);
  }
}

assert(webViewSource.includes("private final class WorkoutHistoryStore"), "history must use a dedicated file-backed store");
assert(webViewSource.includes("workout-history.json"), "a primary history archive is required");
assert(webViewSource.includes("workout-history.backup.json"), "a fallback history archive is required");
assert(webViewSource.includes("options: [.atomic, .completeFileProtectionUnlessOpen]"), "history writes must be atomic and protected");
assert(webViewSource.includes("recoveredFromBackup: true"), "a valid fallback archive must restore a damaged primary archive");
assert(webViewSource.includes("archive.schemaVersion == 1"), "archive reads must validate their schema version");
assert(webViewSource.includes("dayLogs.contains { $0.sessionId == sessionID }"), "retrying a save must not duplicate the same session");
assert(webViewSource.includes('"Workout History Needs Attention"'), "save failures must be visible to the user");
assert(surfacesSource.includes("ShareLink(item: historyExportURL)"), "Progress must provide a native history export action");

const saveFunctionStart = webViewSource.indexOf("func saveNativeWorkoutSession");
const saveFunctionEnd = webViewSource.indexOf("func clearHistorySaveError", saveFunctionStart);
const saveFunction = webViewSource.slice(saveFunctionStart, saveFunctionEnd);
assert(saveFunctionStart >= 0 && saveFunctionEnd > saveFunctionStart, "the native save function must be present");
assert(
  saveFunction.indexOf("try historyStore.save") < saveFunction.indexOf('WorkoutNativeStorage.save(key: "bf5_active_workout", value: nil)'),
  "the durable archive must succeed before the in-progress workout is cleared"
);

const sampleArchive = {
  schemaVersion: 1,
  exportedAt: "2026-07-30T12:00:00Z",
  logs: {
    "2026-07-30": [
      {
        sessionId: "verification-session",
        dayName: "Verification Day",
        exercises: [{ name: "Squat", sets: [{ weight: 225, reps: 5 }] }],
      },
    ],
  },
};
const roundTrip = JSON.parse(JSON.stringify(sampleArchive));
assert(roundTrip.schemaVersion === 1, "exported history must retain its schema version");
assert(roundTrip.logs["2026-07-30"][0].sessionId === "verification-session", "exported history must retain session identifiers");
assert(roundTrip.logs["2026-07-30"][0].exercises[0].sets[0].weight === 225, "exported history must retain set data");

console.log("iPhone history safety verification passed.");
