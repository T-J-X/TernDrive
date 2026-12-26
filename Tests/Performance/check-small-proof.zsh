#!/bin/zsh
set -eu
[[ $# -eq 1 ]]
verified_digests='[]'
while IFS= read -r raw_line; do
    if [[ "$raw_line" == '{"event":"verified_before_cleanup",'* ]]; then
        digest="$(print -r -- "$raw_line" | shasum -a256 | cut -d' ' -f1)"
        verified_digests="$(jq -cn --argjson previous "$verified_digests" --arg digest "$digest" '$previous + [$digest]')"
    fi
done < "$1"
jq -e -s --argjson verifiedDigests "$verified_digests" '
  def close_to($expected): (. - $expected | fabs) <= (($expected | fabs) * 0.000000001 + 0.000000001);
  .[-1] as $report |
  .[0:-1] as $events |
  if $report.kind == "owned_settlement_boundary_guard" then
    ($report.mode == "guardPrecleanup") as $precleanup |
    $report.schema == 1 and $report.result == "PASS_EXPECTED_FAILURE_NO_NEXT_ALLOCATION" and
    $report.originalHandlesClosedOnce and $report.rootRetained == $precleanup and $report.rootRemoved == ($precleanup | not) and
    $report.counters.allocations == 1 and $report.counters.copyCalls == 1 and $report.counters.handleClosePairs == 1 and
    $report.counters.removedRoots == (if $precleanup then 0 else 1 end) and
    $report.counters.verifiedEventsPublished == (if $precleanup then 0 else 1 end) and
    $report.counters.settlementEventsPublished == 0 and ($report.safetyChecks | length) == 12 and
    $report.counters.confirmedPublishedFiles == 1 and $report.counters.confirmedPublishedBytes == 4096 and
    ($report.counters.journalSHA256 | test("^[0-9a-f]{64}$")) and ($report.counters.readback | length) == 1 and
    all($report.counters.readback[]; .prepared.sha256 == .sourceAfter.sha256 and .prepared.sha256 == .destination.sha256 and
      .prepared.identity == .sourceAfter.identity and .prepared.bytes == 4096 and .destination.bytes == 4096) and
    ($events | length) == (if $precleanup then 0 else 1 end) and
    (if $precleanup then
      $report.failureDisposition == "OWNED_ROOT_RETAINED_PRE_CLEANUP_OUTPUT_FAILURE" and ($verifiedDigests | length) == 0
    else
      $report.failureDisposition == "OWNED_ROOT_ALREADY_REMOVED_SETTLEMENT_UNPUBLISHED_NO_ROLLBACK_NO_NEXT_ALLOCATION" and
      $events[0].event == "verified_before_cleanup" and $events[0].value.fixtureRoot == $report.counters.fixtureRoot and
      $events[0].value.fixtureIdentity == $report.counters.fixtureIdentity and
      $events[0].value.confirmedPublishedFiles == 1 and $events[0].value.confirmedPublishedBytes == 4096 and
      $events[0].value.exactOwnedRootRemoved == false and ($events[0].value.allFileHashes | length) == 1 and
      $report.counters.verifiedEventSHA256 == $verifiedDigests[0]
    end)
  else
  ($report.mode == "copyBaseline") as $baseline |
  (if $baseline then 3 else 1 end) as $repetitions |
  (if $baseline then ["10000x4KiB","1x1GiB"] else ["64x4KiB","1x16MiB"] end) as $workloads |
  $report.schema == 1 and $report.uid > 0 and
  ($report.scope | contains(if $baseline then "NOT_APP_OR_PRODUCTION_QUALIFICATION" else "NOT_PRODUCTION_ADMISSION" end)) and
  $report.minimumHeadroomBytes == 5368709120 and $report.optimizedBuildReserveBytes == 536870912 and
  ($report.safetyChecks | length) == 12 and
  ($report.safetyChecks | unique | length) == 12 and
  ($report.safetyChecks | index("actual_hash_before_open_FIFO_refused_nonblocking_FD_guard_restored")) != null and
  ($report.safetyChecks | index("actual_journal_before_open_FIFO_refused_nonblocking_FD_guard_restored")) != null and
  ($report.safetyChecks | index("pure_unique_journal_index_and_duplicate_refusal")) != null and
  ($report.safetyChecks | index("pure_baseline_retained_evidence_headroom_boundary_and_refusal")) != null and
  ($report.cases | length) == 4 * $repetitions and ($events | length) == 8 * $repetitions and
  ($verifiedDigests | length) == 4 * $repetitions and
  ([$report.cases[] | [.workload,.pair,.verificationEnabled]]) ==
    ([$workloads[] as $workload | range(1;$repetitions+1) as $pair |
      (if $pair % 2 == 1 then [false,true] else [true,false] end)[] as $verify | [$workload,$pair,$verify]]) and
  ([$report.cases[].jobID] | unique | length) == 4 * $repetitions and
  ([$report.cases[].fixtureRoot] | unique | length) == 4 * $repetitions and
  all(range(0; $report.cases | length);
    . as $index | $report.cases[$index] as $case | $events[$index * 2] as $event | $events[$index * 2 + 1] as $settlement |
    (if $case.workload == $workloads[0] then (if $baseline then 10000 else 64 end) else 1 end) as $files |
    (if $case.workload == $workloads[0] then 4096 * $files else (if $baseline then 1073741824 else 16777216 end) end) as $bytes |
    (if $baseline then 3 * $bytes + 16777216 + 536870912 else 106430464 end) as $footprint |
    $event.event == "verified_before_cleanup" and
    ($event.value | del(.evidenceDurableBeforeCleanup,.exactOwnedRootRemoved,.allFileHashes)) ==
      ($case | del(.evidenceDurableBeforeCleanup,.exactOwnedRootRemoved,.allFileHashes)) and
    $event.value.evidenceDurableBeforeCleanup == false and $event.value.exactOwnedRootRemoved == false and
    $settlement.event == "settled_after_cleanup" and $settlement.priorVerifiedEventSHA256 == $verifiedDigests[$index] and
    $settlement.value.evidenceDurableBeforeCleanup and $settlement.value.exactOwnedRootRemoved and
    ($settlement.value.allFileHashes | length) == 0 and
    ($settlement.value | del(.allFileHashes)) == ($case | del(.allFileHashes)) and
    $case.caseOrdinal == $index + 1 and $case.filesystem.type == "apfs" and
    $case.fixtureIdentity.user == $report.uid and $case.fixtureIdentity.permissions == 448 and
    $case.allocationFootprintBytes == $footprint and $case.retainedEvidenceBytes > 0 and
    $case.allocationAvailableBytes >= ($report.minimumHeadroomBytes + $footprint + $report.optimizedBuildReserveBytes + $case.retainedEvidenceBytes) and
    $case.elapsedNanoseconds > 0 and $case.confirmedPublishedFiles == $files and $case.confirmedPublishedBytes == $bytes and
    ($case.confirmedBytesPerSecond | close_to($bytes * 1000000000 / $case.elapsedNanoseconds)) and
    ($case.confirmedFilesPerSecond | close_to($files * 1000000000 / $case.elapsedNanoseconds)) and
    $case.receiptRetainedItems == (if $files > 256 then 256 else $files end) and
    $case.journalRecords == $files and ($case.journalSHA256 | test("^[0-9a-f]{64}$")) and
    $case.workerVerifiedRecords == (if $case.verificationEnabled then $files else 0 end) and
    $case.coordinatorActiveAfterReceipt == false and $case.registryRevoked and
    $case.evidenceDurableBeforeCleanup and $case.exactOwnedRootRemoved and
    $case.progress.callbacks > 0 and $case.progress.wrongJobCallbacks == 0 and
    ($case.progress.phases | add) == $case.progress.callbacks and
    (if $case.verificationEnabled then $case.progress.phases.verifying > 0 else $case.progress.phases.verifying == 0 end) and
    ($event.value.allFileHashes | length) == $files and
    ([$event.value.allFileHashes[].prepared.name] | unique | length) == $files and
    (if $baseline then ($case.allFileHashes | length) == 0 else $case.allFileHashes == $event.value.allFileHashes end) and
    all($event.value.allFileHashes[];
      .prepared.sha256 == .sourceAfter.sha256 and .prepared.sha256 == .destination.sha256 and
      .prepared.identity == .sourceAfter.identity and .prepared.bytes == .sourceAfter.bytes and .prepared.bytes == .destination.bytes and
      .prepared.allocatedBytes >= .prepared.bytes and .prepared.identity.user == $report.uid and .destination.identity.user == $report.uid) and
    $case.resourcesAfter.monotonicNanoseconds >= $case.resourcesBefore.monotonicNanoseconds and
    $case.resourcesAfter.userCPUMicroseconds >= $case.resourcesBefore.userCPUMicroseconds and
    $case.resourcesAfter.systemCPUMicroseconds >= $case.resourcesBefore.systemCPUMicroseconds
  ) and
  ([$events[] | select(.event == "verified_before_cleanup") | .value.allFileHashes | length] | add) == (if $baseline then 60006 else 130 end) and
  ($report.summaries | length) == 4 and
  ([$report.summaries[] | [.workload,.verificationEnabled]] | unique | length) == 4 and
  all($report.summaries[];
    . as $summary |
    [$report.cases[] | select(.workload == $summary.workload and .verificationEnabled == $summary.verificationEnabled)] as $group |
    ([$group[].elapsedNanoseconds / 1000000000] | sort) as $elapsed |
    ([$group[].confirmedBytesPerSecond] | sort) as $bytes |
    ([$group[].confirmedFilesPerSecond] | sort) as $files |
    $summary.samples == $repetitions and ($group | length) == $repetitions and
    ($summary.elapsedSecondsMedian | close_to($elapsed[$repetitions / 2 | floor])) and
    ($summary.elapsedSecondsMinimum | close_to($elapsed[0])) and ($summary.elapsedSecondsMaximum | close_to($elapsed[-1])) and
    ($summary.confirmedBytesPerSecondMedian | close_to($bytes[$repetitions / 2 | floor])) and
    ($summary.confirmedBytesPerSecondMinimum | close_to($bytes[0])) and ($summary.confirmedBytesPerSecondMaximum | close_to($bytes[-1])) and
    ($summary.confirmedFilesPerSecondMedian | close_to($files[$repetitions / 2 | floor])) and
    ($summary.confirmedFilesPerSecondMinimum | close_to($files[0])) and ($summary.confirmedFilesPerSecondMaximum | close_to($files[-1]))
  )
  end
' "$1" >/dev/null
print 'PASS fixed mode or bounded output-failure guard; verified SHA-bound settled-before-next-allocation chronology, confirmed journal/hash coverage, close-once and honest retention/removal, bounds/guards/resources and recomputed rates'
