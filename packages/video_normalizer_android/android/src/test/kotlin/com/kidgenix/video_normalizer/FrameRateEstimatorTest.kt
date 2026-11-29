package com.kidgenix.video_normalizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import kotlin.math.roundToLong

class FrameRateEstimatorTest {
    private fun exact(
        frameRate: Double,
        count: Int = 240,
    ): List<Long> = (0 until count).map { (it * 1_000_000.0 / frameRate).roundToLong() }

    /** Timestamps as WebM stores them: rounded to whole milliseconds. */
    private fun milliseconds(
        frameRate: Double,
        count: Int = 240,
    ): List<Long> = (0 until count).map { (it * 1_000.0 / frameRate).roundToLong() * 1_000 }

    @Test
    fun `microsecond timestamps give the exact rate`() {
        assertEquals(30.0, FrameRateEstimator.nominalFrameRate(exact(30.0))!!, 0.001)
        assertEquals(29.97, FrameRateEstimator.nominalFrameRate(exact(30000.0 / 1001))!!, 0.001)
        assertEquals(59.94, FrameRateEstimator.nominalFrameRate(exact(60000.0 / 1001))!!, 0.002)
    }

    @Test
    fun `millisecond timestamps do not inflate the rate`() {
        // The median interval of a 30 fps WebM track is 33 ms, which is
        // 30.3 fps: more than a 30 fps limit allows. The mean is exact.
        assertEquals(30.0, FrameRateEstimator.nominalFrameRate(milliseconds(30.0))!!, 0.02)
        assertEquals(24.0, FrameRateEstimator.nominalFrameRate(milliseconds(24.0))!!, 0.02)
        assertEquals(25.0, FrameRateEstimator.nominalFrameRate(milliseconds(25.0))!!, 0.02)
        assertEquals(60.0, FrameRateEstimator.nominalFrameRate(milliseconds(60.0))!!, 0.05)
    }

    @Test
    fun `a variable frame rate reports the rate it runs at when no frame is skipped`() {
        // 30 fps with every fourth frame missing, and one long pause.
        val times = ArrayList<Long>()
        var time = 0L
        for (index in 0 until 200) {
            times.add(time)
            time +=
                when {
                    index == 50 -> 500_000L
                    index % 4 == 3 -> 66_667L
                    else -> 33_333L
                }
        }
        assertEquals(30.0, FrameRateEstimator.nominalFrameRate(times)!!, 0.01)
    }

    @Test
    fun `decode order does not matter`() {
        val times = exact(30.0, 60).toMutableList()
        // An I P B B pattern in decode order.
        for (index in 1 until times.size - 2 step 3) {
            val reference = times[index + 2]
            times[index + 2] = times[index + 1]
            times[index + 1] = times[index]
            times[index] = reference
        }
        assertEquals(30.0, FrameRateEstimator.nominalFrameRate(times)!!, 0.001)
    }

    @Test
    fun `repeated timestamps are ignored`() {
        val times = exact(25.0, 50).flatMap { listOf(it, it) }
        assertEquals(25.0, FrameRateEstimator.nominalFrameRate(times)!!, 0.001)
    }

    @Test
    fun `too few samples give no rate`() {
        assertNull(FrameRateEstimator.nominalFrameRate(emptyList()))
        assertNull(FrameRateEstimator.nominalFrameRate(listOf(0L, 33_333L)))
        assertNull(FrameRateEstimator.nominalFrameRate(listOf(0L, 0L, 33_333L)))
    }
}
