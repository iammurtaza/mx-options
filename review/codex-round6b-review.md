1. **High — `Receiver.swift:58–67,86–87,106`.** If enabling notifications (`0x00`) fails but enumeration (`0x02`) succeeds, `confirmed` stops retries. Subsequent connections and departures can go unnoticed, leaving ghost sessions. Track both acknowledgments independently and retry failed operations. **Confidence: high.**

2. **Medium — `Receiver.swift:63–67`.** Enumeration stops permanently after five attempts, about 20 seconds. If the receiver recovers afterward, an already-awake mouse can remain undiscovered until another rescan trigger. Continue retrying with capped backoff until confirmed or disconnected. **Confidence: high.**

3. **Medium — `Mouse.swift:117–120,202–213`, `Mice.swift:224,285–286`.** With reversal enabled, a 2S and an M720 lacking hardware inversion share software reversal. If the M720 disconnects while locked, reconciliation is skipped. Unlock only refreshes the configured 2S, leaving neither firmware nor software reversal active. Reconcile inversion on unlock. **Confidence: high.**

4. **Medium — `Mouse.swift:117–120,336–341`.** Enable reversal on a receiver-connected 2S. While its firmware write awaits acknowledgment, an M720 without inversion completes discovery. Reconciliation sees the previous firmware state already matching the new requirement and skips correction. The outstanding write then enables firmware inversion alongside software reversal, cancelling both. Recheck the desired state after successful writes. **Confidence: high.**

5. **Medium — `Scroll.swift:110–115,248–253,366–385`.** Swipe state is still global and reset when switching devices. Hold an M720 tilt, move a separately connected 2S thumb wheel one step, then receive another held-tilt repeat. The cleared cooldown permits a duplicate swipe. Store independent accumulation, timestamps, direction and cooldown per device. **Confidence: high.**

No additional duplicate-session defect, unbounded enumeration loop, or standalone Bluetooth 2S regression found in static review.