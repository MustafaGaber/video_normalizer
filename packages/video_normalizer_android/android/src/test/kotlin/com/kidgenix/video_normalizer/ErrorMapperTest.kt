package com.kidgenix.video_normalizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class ErrorMapperTest {
    @Test
    fun `an io failure while the index is moved is a muxing failure`() {
        val cause = IOException("read failed: EIO (I/O error)")
        val error = ErrorMapper.fromRelocation(cause)
        assertEquals(ErrorCodes.MUXING_FAILED, error.code)
        assertEquals("finalizing", error.details["stage"])
        assertSame(cause, error.cause)
        assertTrue(error.message!!.contains("EIO"))
    }

    @Test
    fun `running out of space while the index is moved is insufficient storage`() {
        val error = ErrorMapper.fromRelocation(IOException("write failed: ENOSPC (No space left on device)"))
        assertEquals(ErrorCodes.INSUFFICIENT_STORAGE, error.code)
    }

    @Test
    fun `an io failure without a message still has a description`() {
        val error = ErrorMapper.fromRelocation(IOException())
        assertEquals(ErrorCodes.MUXING_FAILED, error.code)
        assertTrue(error.message!!.contains("IOException"))
    }

    @Test
    fun `an exception that already has a code keeps it`() {
        val original = ErrorMapper.fromRelocation(IOException("x"))
        assertSame(original, ErrorMapper.toNormalizerException(original))
    }
}
