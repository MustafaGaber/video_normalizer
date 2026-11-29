package com.kidgenix.video_normalizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * JVM unit tests for [CodecConfigParser]. The byte sequences are the leading
 * bytes of real parameter sets as encoders write them.
 */
class CodecConfigParserTest {
    private fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }

    private fun annexB(vararg nal: Int) = bytes(0, 0, 0, 1, *nal)

    // ---- H.264 ----

    @Test
    fun avcMainLevel31() {
        val config = CodecConfigParser.parseAvc(annexB(0x67, 0x4D, 0x40, 0x1F, 0xEC, 0xA0, 0x28, 0x02, 0xDD))
        assertEquals(VideoConfig("main", 31, 8), config)
    }

    @Test
    fun avcHighLevel4IsEightBit() {
        // After level_idc: sps_id = 0 ('1'), chroma_format_idc = 1 ('010'),
        // bit_depth_luma_minus8 = 0 ('1').
        val config = CodecConfigParser.parseAvc(annexB(0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02))
        assertEquals(VideoConfig("high", 40, 8), config)
    }

    @Test
    fun avcHigh10IsTenBit() {
        // bit_depth_luma_minus8 = 2 ('011'): 1 010 011 0 = 0xA6.
        val config = CodecConfigParser.parseAvc(annexB(0x67, 0x6E, 0x00, 0x33, 0xA6, 0x80, 0x00))
        assertEquals(VideoConfig("high10", 51, 10), config)
    }

    @Test
    fun avcConstrainedBaselineIsToldApartFromBaseline() {
        assertEquals(
            VideoConfig("constrained_baseline", 30, 8),
            CodecConfigParser.parseAvc(annexB(0x67, 0x42, 0xC0, 0x1E, 0x95, 0xA0)),
        )
        assertEquals(
            VideoConfig("baseline", 30, 8),
            CodecConfigParser.parseAvc(annexB(0x67, 0x42, 0x00, 0x1E, 0x95, 0xA0)),
        )
    }

    @Test
    fun avcLevel1bIsNotMistakenForLevel11() {
        // level_idc 11 with constraint_set3 in the Baseline profile is Level 1b.
        assertEquals(10, CodecConfigParser.parseAvc(annexB(0x67, 0x42, 0x90, 0x0B, 0x95))?.levelTimesTen)
        // Without the flag it really is Level 1.1.
        assertEquals(11, CodecConfigParser.parseAvc(annexB(0x67, 0x42, 0x80, 0x0B, 0x95))?.levelTimesTen)
    }

    @Test
    fun avcOtherProfilesGetDistinctTokens() {
        assertEquals("extended", CodecConfigParser.parseAvc(annexB(0x67, 0x58, 0x00, 0x1E, 0x95))?.profile)
        assertEquals("high422", CodecConfigParser.parseAvc(annexB(0x67, 0x7A, 0x00, 0x1F, 0xAC))?.profile)
        assertEquals("high444", CodecConfigParser.parseAvc(annexB(0x67, 0xF4, 0x00, 0x1F, 0xAC))?.profile)
    }

    @Test
    fun avcSpsIsFoundAfterOtherNalUnitsAndWithThreeByteStartCodes() {
        // An access unit delimiter (type 9), then the SPS, then a PPS (type 8).
        val csd = bytes(0, 0, 1, 0x09, 0xF0, 0, 0, 1, 0x67, 0x4D, 0x40, 0x1F, 0xEC, 0, 0, 0, 1, 0x68, 0xEE, 0x3C, 0x80)
        assertEquals(VideoConfig("main", 31, 8), CodecConfigParser.parseAvc(csd))
    }

    @Test
    fun avcBareNalWithoutStartCodeIsAccepted() {
        assertEquals(VideoConfig("main", 31, 8), CodecConfigParser.parseAvc(bytes(0x67, 0x4D, 0x40, 0x1F, 0xEC)))
    }

    @Test
    fun avcGarbageYieldsNullInsteadOfAGuess() {
        assertNull(CodecConfigParser.parseAvc(ByteArray(0)))
        assertNull(CodecConfigParser.parseAvc(bytes(0, 0, 0, 1)))
        assertNull(CodecConfigParser.parseAvc(annexB(0x68, 0xEE, 0x3C, 0x80))) // PPS only
        assertNull(CodecConfigParser.parseAvc(annexB(0x67, 0x4D))) // truncated SPS
    }

    @Test
    fun avcTruncatedHighProfileKeepsProfileAndLevelButNotBitDepth() {
        val config = CodecConfigParser.parseAvc(annexB(0x67, 0x64, 0x00, 0x28))
        assertEquals("high", config?.profile)
        assertEquals(40, config?.levelTimesTen)
        assertNull(config?.bitDepth)
    }

    // ---- HEVC ----

    private val hevcVps = intArrayOf(0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x02, 0x20, 0x00, 0x00, 0x03, 0x00, 0x90)

    @Test
    fun hevcMain10Level4WithEmulationPreventionBytes() {
        // SPS as x265 writes it: the zero-heavy compatibility and constraint
        // bits are interrupted by emulation prevention bytes (0x03).
        val sps =
            intArrayOf(
                0x42,
                0x01,
                0x01,
                0x02,
                0x20,
                0x00,
                0x00,
                0x03,
                0x00,
                0x90,
                0x00,
                0x00,
                0x03,
                0x00,
                0x00,
                0x03,
                0x00,
                0x78,
                0xA0,
                0x03,
                0xC0,
            )
        val csd = bytes(0, 0, 0, 1, *hevcVps, 0, 0, 0, 1, *sps, 0, 0, 0, 1, 0x44, 0x01, 0xC1)
        assertEquals(VideoConfig("main10", 40, 10), CodecConfigParser.parseHevc(csd))
    }

    @Test
    fun hevcMainLevel51() {
        val sps =
            intArrayOf(
                0x42,
                0x01,
                0x01,
                0x01,
                0x60,
                0x00,
                0x00,
                0x03,
                0x00,
                0x90,
                0x00,
                0x00,
                0x03,
                0x00,
                0x00,
                0x03,
                0x00,
                0x99,
                0xA0,
                0x01,
                0xE0,
            )
        assertEquals(VideoConfig("main", 51, 8), CodecConfigParser.parseHevc(annexB(*sps)))
    }

    @Test
    fun hevcWithoutSpsYieldsNull() {
        assertNull(CodecConfigParser.parseHevc(annexB(*hevcVps)))
        assertNull(CodecConfigParser.parseHevc(ByteArray(0)))
    }

    // ---- AAC ----

    @Test
    fun aacObjectTypes() {
        // AOT (5 bits) | sampling index (4) | channels (4) ...
        assertEquals("lc", CodecConfigParser.parseAacProfile(bytes(0x11, 0x90))) // AOT 2, 48 kHz, stereo
        assertEquals("lc", CodecConfigParser.parseAacProfile(bytes(0x12, 0x08))) // AOT 2, 44.1 kHz, mono
        assertEquals("main", CodecConfigParser.parseAacProfile(bytes(0x09, 0x90))) // AOT 1
        assertEquals("he", CodecConfigParser.parseAacProfile(bytes(0x2B, 0x92, 0x08, 0x00))) // AOT 5 (SBR)
        assertEquals("he_v2", CodecConfigParser.parseAacProfile(bytes(0xEB, 0x8A, 0x08, 0x00))) // AOT 29 (PS)
        assertEquals("ld", CodecConfigParser.parseAacProfile(bytes(0xB9, 0x90))) // AOT 23
    }

    @Test
    fun aacEscapedObjectTypes() {
        // AOT 31 is an escape: 32 + the next six bits.
        assertEquals("eld", CodecConfigParser.parseAacProfile(bytes(0xF8, 0xE9, 0x00))) // 32 + 7 = 39
        assertEquals("xhe", CodecConfigParser.parseAacProfile(bytes(0xF9, 0x49, 0x00))) // 32 + 10 = 42
    }

    @Test
    fun aacUnknownObjectTypeKeepsItsNumber() {
        assertEquals("aot_17", CodecConfigParser.parseAacProfile(bytes(0x89, 0x90)))
        assertNull(CodecConfigParser.parseAacProfile(bytes(0x11)))
    }
}
