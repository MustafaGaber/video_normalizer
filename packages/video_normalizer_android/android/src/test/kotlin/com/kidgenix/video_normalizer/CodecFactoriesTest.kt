package com.kidgenix.video_normalizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CodecFactoriesTest {
    // CodecProfileLevel.AVCProfileMain / AVCProfileHigh / AVCLevel31
    private val main = 2
    private val high = 8
    private val level31 = 512

    private fun values(
        sdkInt: Int = 34,
        profile: Int = main,
        socModel: String? = "MT6769",
        keyframeIntervalSeconds: Float = 2f,
        maxBFrames: Int? = null,
    ) = EncoderFormatValues(
        bitrate = 2_500_000,
        frameRate = 29.97f,
        profile = profile,
        level = level31,
        keyframeIntervalSeconds = keyframeIntervalSeconds,
        maxBFrames = maxBFrames,
        sdkInt = sdkInt,
        socModel = socModel,
    )

    private fun settings(values: EncoderFormatValues) = VerifiedVideoEncoderFactory.encoderSettings(values)

    @Test
    fun `the requested profile and level reach the encoder unchanged on every api level`() {
        for (sdkInt in 24..36) {
            for (profile in listOf(main, high)) {
                val result = settings(values(sdkInt = sdkInt, profile = profile))
                assertEquals("profile on API $sdkInt", profile, result["profile"])
                assertEquals("level on API $sdkInt", level31, result["level"])
            }
        }
    }

    @Test
    fun `bitrate, mode, frame rate and surface input are always set`() {
        val result = settings(values())
        assertEquals(2_500_000, result["bitrate"])
        assertEquals(1, result["bitrate-mode"]) // BITRATE_MODE_VBR
        assertEquals(30, result["frame-rate"])
        assertEquals(0x7F000789, result["color-format"]) // COLOR_FormatSurface
    }

    @Test
    fun `the key frame interval is fractional from api 25 and whole seconds before`() {
        assertEquals(2.5f, settings(values(keyframeIntervalSeconds = 2.5f))["i-frame-interval"])
        assertEquals(2, settings(values(sdkInt = 24, keyframeIntervalSeconds = 2.5f))["i-frame-interval"])
        // Never zero, which would make every frame a key frame.
        assertEquals(1, settings(values(sdkInt = 24, keyframeIntervalSeconds = 0.5f))["i-frame-interval"])
    }

    @Test
    fun `the encoder runs unthrottled except where that is known to fail`() {
        val api24 = settings(values(sdkInt = 24))
        assertFalse(api24.containsKey("priority"))
        assertFalse(api24.containsKey("operating-rate"))

        val api26 = settings(values(sdkInt = 26))
        assertEquals(1, api26["priority"])
        assertEquals(30, api26["operating-rate"])

        assertEquals(Int.MAX_VALUE, settings(values(sdkInt = 33))["operating-rate"])
        assertEquals(1000, settings(values(sdkInt = 33, socModel = "SM8550"))["operating-rate"])
        assertEquals(Int.MAX_VALUE, settings(values(sdkInt = 35, socModel = "SM8550"))["operating-rate"])
        assertEquals(Int.MAX_VALUE, settings(values(sdkInt = 30, socModel = null))["operating-rate"])
    }

    @Test
    fun `b-frames are only limited when asked for and from api 29`() {
        assertFalse(settings(values()).containsKey("max-bframes"))
        assertEquals(0, settings(values(maxBFrames = 0))["max-bframes"])
        assertFalse(settings(values(sdkInt = 28, maxBFrames = 0)).containsKey("max-bframes"))
    }

    // ---- DecoderSupport ----

    private fun declared(
        sizeSupported: Boolean = true,
        sizeAndRateSupported: Boolean = true,
        isHevc: Boolean = true,
        tenBitHevc: Boolean = true,
    ) = DecoderSupport.Declared(sizeSupported, sizeAndRateSupported, isHevc, tenBitHevc)

    private fun reason(
        tenBit: Boolean,
        declared: DecoderSupport.Declared,
        frameRate: Double? = 60.038,
    ) = DecoderSupport.unsupportedReason("c2.mtk.hevc.decoder", 720, 1280, frameRate, tenBit, declared)

    @Test
    fun `a decoder that covers the source gives no reason`() {
        assertNull(reason(tenBit = true, declared = declared()))
        assertNull(reason(tenBit = false, declared = declared(tenBitHevc = false)))
    }

    @Test
    fun `a 10-bit hevc source on an 8-bit hevc decoder is named`() {
        val text = reason(tenBit = true, declared = declared(tenBitHevc = false))!!
        assertTrue(text, text.contains("c2.mtk.hevc.decoder") && text.contains("10-bit HEVC"))
    }

    @Test
    fun `a 10-bit source is not held against a decoder for another codec`() {
        assertNull(reason(tenBit = true, declared = declared(isHevc = false, tenBitHevc = false)))
    }

    @Test
    fun `an unsupported size or rate is named`() {
        val size = reason(tenBit = false, declared = declared(sizeSupported = false, sizeAndRateSupported = false))!!
        assertTrue(size, size.endsWith("720x1280"))
        val rate = reason(tenBit = false, declared = declared(sizeAndRateSupported = false))!!
        assertTrue(rate, rate.contains("720x1280 at 60.04 frames per second"))
        // Without a known rate only the size can be judged.
        assertNull(reason(tenBit = false, declared = declared(sizeAndRateSupported = false), frameRate = null))
    }
}
