package com.kidgenix.video_normalizer

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.Random

class FastStartRelocatorTest {
    @get:Rule
    val folder = TemporaryFolder()

    // ---- building blocks -------------------------------------------------

    private fun bytes(vararg parts: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        parts.forEach(out::write)
        return out.toByteArray()
    }

    private fun box(
        type: String,
        vararg payload: ByteArray,
    ): ByteArray {
        val body = bytes(*payload)
        return bytes(
            ByteBuffer
                .allocate(8)
                .putInt(body.size + 8)
                .put(type.toByteArray())
                .array(),
            body,
        )
    }

    /** A box whose size is stored in the 64-bit `largesize` field. */
    private fun wideBox(
        type: String,
        payload: ByteArray,
    ): ByteArray =
        bytes(
            ByteBuffer
                .allocate(16)
                .putInt(1)
                .put(type.toByteArray())
                .putLong(payload.size + 16L)
                .array(),
            payload,
        )

    private fun filler(
        size: Int,
        seed: Int,
    ): ByteArray = ByteArray(size).also { Random(seed.toLong()).nextBytes(it) }

    private fun stco(offsets: List<Long>): ByteArray {
        val payload = ByteBuffer.allocate(8 + offsets.size * 4).putInt(0).putInt(offsets.size)
        offsets.forEach { payload.putInt(it.toInt()) }
        return box("stco", payload.array())
    }

    private fun co64(offsets: List<Long>): ByteArray {
        val payload = ByteBuffer.allocate(8 + offsets.size * 8).putInt(0).putInt(offsets.size)
        offsets.forEach { payload.putLong(it) }
        return box("co64", payload.array())
    }

    private fun trak(
        id: Int,
        chunkOffsets: ByteArray,
    ): ByteArray =
        box(
            "trak",
            box("tkhd", filler(84, id)),
            box("edts", box("elst", filler(20, id + 100))),
            box(
                "mdia",
                box("mdhd", filler(24, id + 200)),
                box("hdlr", filler(33, id + 300)),
                box(
                    "minf",
                    box("vmhd", filler(12, id + 400)),
                    box("dinf", box("dref", filler(20, id + 500))),
                    box(
                        "stbl",
                        box("stsd", filler(90, id + 600)),
                        box("stts", filler(16, id + 700)),
                        chunkOffsets,
                        box("stsz", filler(48, id + 800)),
                    ),
                ),
            ),
        )

    private fun moov(vararg tracks: ByteArray): ByteArray =
        box("moov", box("mvhd", filler(100, 1)), *tracks, box("udta", box("meta", filler(40, 2))))

    private val ftyp = box("ftyp", "isom".toByteArray(), ByteArray(4), "isomiso2avc1mp41".toByteArray())

    /** Two tracks whose chunks alternate inside the media data. */
    private class Media(
        val chunks: List<ByteArray>,
    ) {
        val payload: ByteArray = ByteArrayOutputStream().also { out -> chunks.forEach(out::write) }.toByteArray()

        /** The offset of every chunk when the media payload starts at [payloadStart]. */
        fun offsets(payloadStart: Long): List<Long> {
            var at = payloadStart
            return chunks.map { chunk -> at.also { at += chunk.size } }
        }
    }

    private fun media(
        chunkCount: Int = 40,
        maxChunkSize: Int = 5_000,
    ): Media {
        val random = Random(42)
        return Media(List(chunkCount) { index -> filler(1 + random.nextInt(maxChunkSize), 1_000 + index) })
    }

    private fun List<Long>.video() = filterIndexed { index, _ -> index % 2 == 0 }

    private fun List<Long>.audio() = filterIndexed { index, _ -> index % 2 == 1 }

    private fun write(
        name: String,
        vararg parts: ByteArray,
    ): File = folder.newFile(name).also { it.writeBytes(bytes(*parts)) }

    private fun relocate(
        file: File,
        stepBytes: Long = FastStartRelocator.STEP_BYTES,
    ): Int {
        val relocator = FastStartRelocator.open(file)
        assertNotNull("the file needs relocation", relocator)
        var steps = 0
        relocator!!.use {
            var previous = it.movedBytes
            do {
                val finished = it.step(stepBytes)
                steps++
                assertTrue("progress never goes backwards", it.movedBytes >= previous)
                assertTrue(it.movedBytes <= it.totalBytes)
                previous = it.movedBytes
            } while (!finished)
            assertEquals(it.totalBytes, it.movedBytes)
            assertTrue("a finished relocation stays finished", it.step())
        }
        return steps
    }

    private fun assertRefusedUntouched(
        file: File,
        reasonContains: String,
    ) {
        val before = file.readBytes()
        try {
            FastStartRelocator.open(file)?.close()
            fail("expected the layout to be refused")
        } catch (e: FastStartUnsupportedException) {
            assertTrue("reason was: ${e.reason}", e.reason.contains(reasonContains))
        }
        assertArrayEquals("a refused file must not be modified", before, file.readBytes())
    }

    // ---- tests -----------------------------------------------------------

    @Test
    fun `the index is moved in front of the media data and every chunk is still found`() {
        val media = media()
        val oldStart = ftyp.size + 8L
        val old = media.offsets(oldStart)
        val oldMoov = moov(trak(1, stco(old.video())), trak(2, stco(old.audio())))
        val file = write("plain.mp4", ftyp, box("mdat", media.payload), oldMoov)

        relocate(file)

        val newStart = ftyp.size + oldMoov.size + 8L
        val new = media.offsets(newStart)
        val expectedMoov = moov(trak(1, stco(new.video())), trak(2, stco(new.audio())))
        // Byte for byte: only the offsets differ, everything else is untouched.
        assertArrayEquals(bytes(ftyp, expectedMoov, box("mdat", media.payload)), file.readBytes())
        // And each chunk really is where its offset says.
        val result = file.readBytes()
        media.chunks.forEachIndexed { index, chunk ->
            val at = new[index].toInt()
            assertArrayEquals("chunk $index", chunk, result.copyOfRange(at, at + chunk.size))
        }
        // The plugin's own analyzer agrees.
        val scan = Mp4BoxScanner.scan(ArrayByteSource(result))
        assertEquals(true, scan.isFastStart)
        assertEquals(false, scan.isTruncated)
    }

    @Test
    fun `64-bit chunk offsets are shifted too`() {
        val media = media()
        val old = media.offsets(ftyp.size + 8L)
        val oldMoov = moov(trak(1, co64(old.video())), trak(2, stco(old.audio())))
        val file = write("co64.mp4", ftyp, box("mdat", media.payload), oldMoov)

        relocate(file)

        val new = media.offsets(ftyp.size + oldMoov.size + 8L)
        val expectedMoov = moov(trak(1, co64(new.video())), trak(2, stco(new.audio())))
        assertArrayEquals(bytes(ftyp, expectedMoov, box("mdat", media.payload)), file.readBytes())
    }

    @Test
    fun `padding boxes are dropped, also when that moves the media data towards the start`() {
        val media = media()
        val padding = box("free", ByteArray(400_000))
        val old = media.offsets(ftyp.size + padding.size + 8L)
        val oldMoov = moov(trak(1, stco(old.video())), trak(2, stco(old.audio())))
        val file =
            write("padded.mp4", ftyp, padding, box("mdat", media.payload), box("free", ByteArray(64)), oldMoov, box("skip", ByteArray(8)))

        relocate(file)

        val new = media.offsets(ftyp.size + oldMoov.size + 8L)
        assertTrue("the media data moved towards the start", new.first() < old.first())
        val expectedMoov = moov(trak(1, stco(new.video())), trak(2, stco(new.audio())))
        assertArrayEquals(bytes(ftyp, expectedMoov, box("mdat", media.payload)), file.readBytes())
    }

    @Test
    fun `media data with a 64-bit box size is moved as it is`() {
        val media = media()
        val old = media.offsets(ftyp.size + 16L)
        val oldMoov = moov(trak(1, stco(old)))
        val file = write("largesize.mp4", ftyp, wideBox("mdat", media.payload), oldMoov)

        relocate(file)

        val new = media.offsets(ftyp.size + oldMoov.size + 16L)
        assertArrayEquals(bytes(ftyp, moov(trak(1, stco(new))), wideBox("mdat", media.payload)), file.readBytes())
    }

    @Test
    fun `several megabytes are moved in small overlapping steps`() {
        // More than three blocks of media data, moved by less than one block,
        // so every block overlaps its own destination.
        val media = media(chunkCount = 60, maxChunkSize = 120_000)
        assertTrue(media.payload.size > 3 * FastStartRelocator.BLOCK_BYTES)
        val old = media.offsets(ftyp.size + 8L)
        val oldMoov = moov(trak(1, stco(old.video())), trak(2, co64(old.audio())))
        val file = write("large.mp4", ftyp, box("mdat", media.payload), oldMoov)

        val steps = relocate(file, stepBytes = 300_000)

        assertTrue("the work was split into several steps, was $steps", steps >= 3)
        val new = media.offsets(ftyp.size + oldMoov.size + 8L)
        val expectedMoov = moov(trak(1, stco(new.video())), trak(2, co64(new.audio())))
        assertArrayEquals(bytes(ftyp, expectedMoov, box("mdat", media.payload)), file.readBytes())
    }

    @Test
    fun `a file that already starts with its index is left alone`() {
        val media = media()
        val moov = moov(trak(1, stco(media.offsets(0))))
        val new = media.offsets(ftyp.size + moov.size + 8L)
        val file = write("faststart.mp4", ftyp, moov(trak(1, stco(new))), box("mdat", media.payload))
        val before = file.readBytes()

        assertNull(FastStartRelocator.open(file))

        assertArrayEquals(before, file.readBytes())
    }

    @Test
    fun `layouts it does not understand are refused and not touched`() {
        val media = media(chunkCount = 6)
        val mdat = box("mdat", media.payload)
        val good = moov(trak(1, stco(media.offsets(ftyp.size + 8L))))

        assertRefusedUntouched(write("no_ftyp.mp4", box("free", ByteArray(8)), mdat, good), "does not start with an ftyp")
        assertRefusedUntouched(write("no_moov.mp4", ftyp, mdat), "exactly one moov and one mdat")
        assertRefusedUntouched(write("two_mdat.mp4", ftyp, mdat, mdat, good), "exactly one moov and one mdat")
        assertRefusedUntouched(write("fragmented.mp4", ftyp, mdat, box("moof", ByteArray(16)), good), "unexpected top-level box 'moof'")
        assertRefusedUntouched(write("uuid.mp4", ftyp, mdat, good, box("uuid", ByteArray(32))), "unexpected top-level box 'uuid'")
        assertRefusedUntouched(write("stray.mp4", ftyp, mdat, good, ByteArray(5)), "stray bytes")
        assertRefusedUntouched(write("cut.mp4", ftyp, mdat, good.copyOf(good.size - 10)), "invalid size")

        val outside = moov(trak(1, stco(media.offsets(ftyp.size + 8L).map { it + 1_000_000 })))
        assertRefusedUntouched(write("outside.mp4", ftyp, mdat, outside), "outside the media data")

        val wrongCount =
            moov(
                trak(
                    1,
                    box(
                        "stco",
                        ByteBuffer
                            .allocate(12)
                            .putInt(0)
                            .putInt(9)
                            .putInt(40)
                            .array(),
                    ),
                ),
            )
        assertRefusedUntouched(write("count.mp4", ftyp, mdat, wrongCount), "does not match its entry count")
    }

    @Test
    fun `32-bit offsets that would overflow are widened to 64 bits`() {
        val offsets = listOf(40L, 4_000L, 4_000_000_000L)
        val narrow = moov(trak(1, stco(offsets)), trak(2, co64(offsets)))
        assertEquals(3L, FastStartRelocator.countNarrowOffsets(narrow))

        // Still fits: nothing changes shape.
        assertArrayEquals(
            moov(trak(1, stco(offsets.map { it + 100 })), trak(2, co64(offsets.map { it + 100 }))),
            FastStartRelocator.shiftChunkOffsets(narrow, 100, widen = false),
        )

        // 4 000 000 000 + 400 000 000 no longer fits into 32 bits.
        val shift = 400_000_000L
        try {
            FastStartRelocator.shiftChunkOffsets(narrow, shift, widen = false)
            fail("expected the overflow to be detected")
        } catch (_: FastStartRelocator.NeedsWideOffsets) {
            // Expected.
        }
        val widened = FastStartRelocator.shiftChunkOffsets(narrow, shift, widen = true)
        // Every enclosing box has its size corrected, so the result equals a
        // moov that was built with 64-bit tables in the first place.
        assertArrayEquals(moov(trak(1, co64(offsets.map { it + shift })), trak(2, co64(offsets.map { it + shift }))), widened)
        assertEquals(narrow.size + 4 * 3, widened.size)
        assertEquals(0L, FastStartRelocator.countNarrowOffsets(widened))
    }
}
