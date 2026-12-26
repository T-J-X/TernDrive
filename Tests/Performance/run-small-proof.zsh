#!/bin/zsh
set -eu
set -o pipefail
if [[ $# -ne 1 || ( "${1:-}" != --small-proof && "${1:-}" != --copy-baseline && "${1:-}" != --guard-precleanup && "${1:-}" != --guard-settlement ) ]]; then
    print 'OPT-IN REQUIRED: fixed small-proof/copy-baseline/guard-precleanup/guard-settlement; no root/device/count/size arguments accepted.'
    exit 2
fi
repository='/Users/terry/Documents/ChatGPT/Mac NTFS'
real_uid="$(/usr/bin/id -ru)"
effective_uid="$(/usr/bin/id -u)"
[[ "$real_uid" != 0 && "$real_uid" == "$effective_uid" ]]
cd "$repository"
[[ "$(pwd -P)" == "$repository" && -d .build && ! -L .build ]]
umask 077
setopt NO_CLOBBER
mode="$1"
slice=a
output=small-proof.log
if [[ "$mode" != --small-proof ]]; then
    slice=b
    case "$mode" in
        --copy-baseline) output=baseline.log ;;
        --guard-precleanup) output=guard-precleanup.log ;;
        --guard-settlement) output=guard-settlement.log ;;
    esac
fi
candidate_root=".build/polish-perf-core-$slice-$(date '+%Y%m%d-%H%M')-$(uuidgen | cut -c1-8)"
mkdir -m 700 "$candidate_root"
print "$candidate_root" > "$candidate_root/candidate-root.txt"
print "CANDIDATE_ROOT=$candidate_root"
{ sw_vers; uname -m; xcodebuild -version; xcrun swiftc --version; xcrun --sdk macosx --show-sdk-build-version; } > "$candidate_root/host-toolchain.log" 2>&1
df -k . > "$candidate_root/prebuild-df-snapshot.log"
swift build --package-path Packages/MacNTFSCore --scratch-path "$candidate_root/optimized" --configuration release --target TransferKit -Xswiftc -strict-concurrency=complete -v > "$candidate_root/optimized-build.log" 2>&1
print 0 > "$candidate_root/build.exit-code"
products="$(swift build --package-path Packages/MacNTFSCore --scratch-path "$candidate_root/optimized" --configuration release --show-bin-path)"
print "$products" > "$candidate_root/actual-products-path.txt"
objects=("$products/DiskDomain.o" "$products/TransferKit.o")
print -rl -- "${objects[@]}" > "$candidate_root/linked-object-paths.txt"
shasum -a 256 "${objects[@]}" > "$candidate_root/linked-object-sha256.txt"
xcrun swiftc -O -parse-as-library -swift-version 6 -strict-concurrency=complete -target arm64-apple-macos27.0 -I "$products" Tests/Performance/PrivateFixtureIO.swift Tests/Performance/ProofConfiguration.swift Tests/Performance/ContainedTransferProof.swift "${objects[@]}" -o "$candidate_root/contained-transfer-proof" > "$candidate_root/harness-compile.log" 2>&1
print 0 > "$candidate_root/compile.exit-code"
set +e
"$candidate_root/contained-transfer-proof" > "$candidate_root/no-opt-in.log" 2>&1
refusal_status=$?
print "$refusal_status" > "$candidate_root/no-opt-in.exit-code"
set -e
[[ "$refusal_status" == 2 ]]
NSUnbufferedIO=YES "$candidate_root/contained-transfer-proof" "$mode" > "$candidate_root/$output" 2>&1 || {
    result=$?
    print "$result" > "$candidate_root/proof.exit-code"
    print "Proof failed/blocked; all evidence and failed/uncertain owned roots retained. See $candidate_root/$output"
    exit "$result"
}
print 0 > "$candidate_root/proof.exit-code"
zsh Tests/Performance/check-small-proof.zsh "$candidate_root/$output" > "$candidate_root/result-check.log" 2>&1
print 0 > "$candidate_root/result-check.exit-code"
print "PASS $mode optimized native-policy APFS cases; candidate pending containment/artifact review: $candidate_root"
