package com.kidgenix.video_normalizer

/** Derives a track's nominal frame rate from the timestamps of its samples. */
internal object FrameRateEstimator {
    /**
     * Sample intervals that differ by no more than this are treated as one
     * constant interval whose timestamps were rounded. WebM stores timestamps
     * in milliseconds, so a 30 fps track has intervals of 33 and 34 ms.
     */
    const val ROUNDING_SPREAD_US = 2_000L

    /**
     * Returns the nominal frame rate for the given presentation times, in
     * microseconds and in any order, or null when there are too few samples.
     *
     * * Constant frame rate: the mean interval, which is exact even when every
     *   single timestamp was rounded.
     * * Variable frame rate: the median interval, that is, the rate the
     *   recording runs at when it does not skip frames. A phone camera that
     *   drops frames in low light is still a "30 fps" recording.
     */
    fun nominalFrameRate(presentationTimesUs: List<Long>): Double? {
        if (presentationTimesUs.size < 3) return null
        // Decode order differs from presentation order when there are B-frames.
        val times = presentationTimesUs.sorted()
        val intervals = (1 until times.size).map { times[it] - times[it - 1] }.filter { it > 0 }.sorted()
        if (intervals.size < 2) return null
        return if (intervals.last() - intervals.first() <= ROUNDING_SPREAD_US) {
            intervals.size * 1_000_000.0 / intervals.sum()
        } else {
            1_000_000.0 / intervals[intervals.size / 2]
        }
    }
}
