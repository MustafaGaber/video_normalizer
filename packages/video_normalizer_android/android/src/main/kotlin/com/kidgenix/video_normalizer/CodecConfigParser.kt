package com.kidgenix.video_normalizer

/** What a codec configuration record says about a video stream. */
internal data class VideoConfig(
    /** A lower-case profile token, for example `main` or `high10`. */
    val profile: String?,
    /** The level multiplied by ten: 31 for H.264 Level 3.1. */
    val levelTimesTen: Int?,
    val bitDepth: Int?,
)

/**
 * Reads profile, level and bit depth straight from codec configuration data
 * (the `csd-0` buffer that `MediaExtractor` exposes).
 *
 * `MediaFormat.KEY_PROFILE` and `KEY_LEVEL` are optional and their presence
 * varies between Android versions and vendors. The sequence parameter set is
 * the ground truth, so it is parsed directly. Everything here is pure and has
 * no Android dependencies, which keeps it unit-testable on the JVM.
 */
internal object CodecConfigParser {
    private const val NAL_SPS_AVC = 7
    private const val NAL_SPS_HEVC = 33

    /** H.264 profiles whose SPS carries chroma format and bit depth fields. */
    private val AVC_HIGH_PROFILE_IDCS = setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)

    /** Parses an Annex-B (start-code delimited) H.264 `csd-0` buffer. */
    fun parseAvc(csd: ByteArray): VideoConfig? {
        val sps =
            findNal(csd, headerBytes = 1) { header -> (header[0].toInt() and 0x1F) == NAL_SPS_AVC }
                ?: return null
        return parseAvcSps(sps)
    }

    /** Parses an H.264 SPS NAL unit, including its one-byte NAL header. */
    fun parseAvcSps(nal: ByteArray): VideoConfig? {
        val rbsp = unescape(nal, start = 1)
        if (rbsp.size < 3) return null
        val profileIdc = rbsp[0].toInt() and 0xFF
        val constraints = rbsp[1].toInt() and 0xFF
        val levelIdc = rbsp[2].toInt() and 0xFF
        val constraintSet1 = constraints and 0x40 != 0
        val constraintSet3 = constraints and 0x10 != 0

        val profile =
            when (profileIdc) {
                66 -> if (constraintSet1) "constrained_baseline" else "baseline"
                77 -> "main"
                88 -> "extended"
                100 -> "high"
                110 -> "high10"
                122 -> "high422"
                244 -> "high444"
                else -> "profile_$profileIdc"
            }
        // Level 1b is signalled as level_idc 11 with constraint_set3 in the
        // Baseline, Main and Extended profiles, and as level_idc 9 otherwise.
        val level =
            when {
                levelIdc == 9 -> 10
                levelIdc == 11 && constraintSet3 && profileIdc in setOf(66, 77, 88) -> 10
                else -> levelIdc
            }

        var bitDepth: Int? = 8
        if (profileIdc in AVC_HIGH_PROFILE_IDCS) {
            bitDepth =
                try {
                    val bits = BitReader(rbsp, startByte = 3)
                    bits.readUnsignedExpGolomb() // seq_parameter_set_id
                    val chromaFormatIdc = bits.readUnsignedExpGolomb()
                    if (chromaFormatIdc == 3) bits.readBits(1) // separate_colour_plane_flag
                    bits.readUnsignedExpGolomb() + 8 // bit_depth_luma_minus8
                } catch (_: IndexOutOfBoundsException) {
                    null
                }
        }
        return VideoConfig(profile, level, bitDepth)
    }

    /** Parses an Annex-B HEVC `csd-0` buffer (VPS, SPS and PPS NAL units). */
    fun parseHevc(csd: ByteArray): VideoConfig? {
        val sps =
            findNal(csd, headerBytes = 2) { header -> ((header[0].toInt() shr 1) and 0x3F) == NAL_SPS_HEVC }
                ?: return null
        // After the two-byte NAL header: 4 bits VPS id, 3 bits max sub-layers,
        // 1 bit nesting flag, then profile_tier_level: 2 bits profile space,
        // 1 bit tier, 5 bits profile idc, 32 compatibility flags, 48 constraint
        // bits, 8 bits level idc. Emulation prevention bytes are common in the
        // constraint bits, so the payload must be unescaped first.
        val rbsp = unescape(sps, start = 2)
        if (rbsp.size < 13) return null
        val profileIdc = rbsp[1].toInt() and 0x1F
        val levelIdc = rbsp[12].toInt() and 0xFF
        val profile =
            when (profileIdc) {
                1 -> "main"
                2 -> "main10"
                3 -> "main_still_picture"
                4 -> "rext"
                else -> "profile_$profileIdc"
            }
        val bitDepth =
            when (profileIdc) {
                1, 3 -> 8
                2 -> 10
                else -> null
            }
        // general_level_idc is thirty times the level number.
        return VideoConfig(profile, levelIdc / 3, bitDepth)
    }

    /**
     * Returns the AAC object type from an AudioSpecificConfig as a token:
     * `lc`, `he`, `he_v2`, `main`, `ld`, `eld`, `xhe`, or `aot_<n>`.
     */
    fun parseAacProfile(audioSpecificConfig: ByteArray): String? {
        if (audioSpecificConfig.size < 2) return null
        return try {
            val bits = BitReader(audioSpecificConfig, startByte = 0)
            var objectType = bits.readBits(5)
            if (objectType == 31) objectType = 32 + bits.readBits(6)
            aacProfileToken(objectType)
        } catch (_: IndexOutOfBoundsException) {
            null
        }
    }

    /** Maps an MPEG-4 audio object type to the token used on the channel. */
    fun aacProfileToken(objectType: Int): String =
        when (objectType) {
            1 -> "main"
            2 -> "lc"
            5 -> "he"
            29 -> "he_v2"
            23 -> "ld"
            39 -> "eld"
            42 -> "xhe"
            else -> "aot_$objectType"
        }

    /** Finds the first NAL unit accepted by [matches] in an Annex-B buffer. */
    private fun findNal(
        data: ByteArray,
        headerBytes: Int,
        matches: (ByteArray) -> Boolean,
    ): ByteArray? {
        var index = 0
        var nalStart = -1
        while (index + 3 <= data.size) {
            val startCode = data[index].toInt() == 0 && data[index + 1].toInt() == 0 && data[index + 2].toInt() == 1
            if (startCode) {
                if (nalStart >= 0) {
                    // Trailing zero bytes belong to the next start code.
                    var end = index
                    while (end > nalStart && data[end - 1].toInt() == 0) end--
                    val nal = data.copyOfRange(nalStart, end)
                    if (nal.size > headerBytes && matches(nal)) return nal
                }
                nalStart = index + 3
                index += 3
            } else {
                index++
            }
        }
        if (nalStart in 0 until data.size) {
            val nal = data.copyOfRange(nalStart, data.size)
            if (nal.size > headerBytes && matches(nal)) return nal
        }
        // No start code at all: the buffer may be a bare NAL unit.
        if (nalStart < 0 && data.size > headerBytes && matches(data)) return data
        return null
    }

    /** Removes emulation prevention bytes (`00 00 03` becomes `00 00`). */
    private fun unescape(
        nal: ByteArray,
        start: Int,
    ): ByteArray {
        val out = ByteArray(nal.size - start)
        var length = 0
        var zeros = 0
        for (i in start until nal.size) {
            val byte = nal[i]
            if (zeros >= 2 && byte.toInt() == 3) {
                zeros = 0
                continue
            }
            out[length++] = byte
            zeros = if (byte.toInt() == 0) zeros + 1 else 0
        }
        return out.copyOf(length)
    }

    /** Reads bits most-significant first. Throws when the data runs out. */
    private class BitReader(
        private val data: ByteArray,
        startByte: Int,
    ) {
        private var bitPosition = startByte * 8

        fun readBits(count: Int): Int {
            var value = 0
            repeat(count) {
                val byteIndex = bitPosition ushr 3
                if (byteIndex >= data.size) throw IndexOutOfBoundsException()
                val bit = (data[byteIndex].toInt() ushr (7 - (bitPosition and 7))) and 1
                value = (value shl 1) or bit
                bitPosition++
            }
            return value
        }

        fun readUnsignedExpGolomb(): Int {
            var leadingZeros = 0
            while (readBits(1) == 0) {
                leadingZeros++
                if (leadingZeros > 31) throw IndexOutOfBoundsException()
            }
            return if (leadingZeros == 0) 0 else (1 shl leadingZeros) - 1 + readBits(leadingZeros)
        }
    }
}
