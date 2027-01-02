# Depth preview acceptance (simulator)

Build 428's first run did not reach the 24 XCTest cases. The simulator exited
before them, waiting for a file written by the GPU completion callback. Some
earlier screenshots show SpringBoard or the launch screen. Process existence
alone was not evidence that the requested screen was on screen. That run did
not preserve the depth failure screen, surface state or a per-launch receipt,
so it cannot identify the cause of the missing callback.

In simulator Debug smoke runs each scene now waits for its own nonce, process
ID, launch argument and foreground key window to receive display ticks. The
depth witness additionally requires the actual Metal command to have completed
with nonzero remembered geometry AND the two existing ready/count checks.
Missing or stale data is a failure. A paused preview whose first display
request met a temporarily unavailable drawable can request a bounded number of
new draws; rendering is still gated by view lifecycle and thermal state. No
continuous redraw is added to device/background navigation.

On failure the workflow attaches the current screen and bounded stage records
under simulator-diagnostics. Local parser/receipt tests aren't a substitute
for a passing Apple run; the synthetic scene isn't evidence of physical LiDAR.
