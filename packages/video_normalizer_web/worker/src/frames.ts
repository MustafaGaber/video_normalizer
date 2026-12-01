// Frame-rate estimation and frame selection. Pure; no browser APIs.

/**
 * Sample intervals that differ by no more than this are treated as one
 * constant interval whose timestamps were rounded (WebM stores milliseconds).
 */
export const ROUNDING_SPREAD_US = 2_000;

/**
 * The nominal frame rate for the given presentation times, in microseconds
 * and in any order, or null when there are too few samples.
 *
 * Constant frame rate: the mean interval. Variable frame rate: the median
 * interval. The same rule as FrameRateEstimator.kt.
 */
export function nominalFrameRate(presentationTimesUs: number[]): number | null {
  if (presentationTimesUs.length < 3) return null;
  const times = [...presentationTimesUs].sort((a, b) => a - b);
  const intervals: number[] = [];
  for (let i = 1; i < times.length; i++) {
    const interval = times[i]! - times[i - 1]!;
    if (interval > 0) intervals.push(interval);
  }
  if (intervals.length < 2) return null;
  intervals.sort((a, b) => a - b);
  if (intervals[intervals.length - 1]! - intervals[0]! <= ROUNDING_SPREAD_US) {
    const sum = intervals.reduce((a, b) => a + b, 0);
    return (intervals.length * 1_000_000) / sum;
  }
  return 1_000_000 / intervals[Math.floor(intervals.length / 2)]!;
}

/**
 * Decides, frame by frame, which decoded frames are encoded.
 *
 * Presentation timestamps of the frames that are kept are never changed.
 */
export class FrameSelector {
  private readonly mode: 'keep' | 'decimate' | 'cap';
  private readonly factor: number;
  private readonly intervalSeconds: number;
  private index = 0;
  private nextAllowed = -Infinity;

  constructor(mode: 'keep' | 'decimate' | 'cap', decimationFactor: number, cap: number | null) {
    this.mode = mode;
    this.factor = Math.max(1, Math.floor(decimationFactor));
    this.intervalSeconds = cap !== null && cap > 0 ? 1 / cap : 0;
  }

  /** Whether the frame presented at [timestampSeconds] is kept. Call once per frame, in order. */
  keep(timestampSeconds: number): boolean {
    const index = this.index++;
    switch (this.mode) {
      case 'keep':
        return true;
      case 'decimate':
        return index % this.factor === 0;
      case 'cap': {
        // Frames are admitted on a grid of 1/cap, so the long-run rate never
        // exceeds the cap. A frame may arrive up to the rounding spread
        // early (container timestamps are rounded) without being dropped.
        const slack = ROUNDING_SPREAD_US / 1_000_000;
        if (timestampSeconds + slack < this.nextAllowed) return false;
        this.nextAllowed = Math.max(this.nextAllowed, timestampSeconds - slack) + this.intervalSeconds;
        return true;
      }
    }
  }
}

/** Keeps several producers within [maxGapSeconds] of the slowest one. */
export class TrackSynchronizer {
  private readonly positions = new Map<string, number>();
  private waiters: { timestamp: number; resolve: () => void }[] = [];
  private readonly maxGapSeconds: number;
  private released = false;

  constructor(maxGapSeconds = 1) {
    this.maxGapSeconds = maxGapSeconds;
  }

  declare(track: string): void {
    this.positions.set(track, -Infinity);
  }

  /** Records that [track] reached [timestamp]; resolves once it may go on. */
  async advance(track: string, timestamp: number): Promise<void> {
    const current = this.positions.get(track);
    if (current === undefined) return;
    this.positions.set(track, Math.max(current, timestamp));
    const slowest = this.release();
    if (!this.released && timestamp - slowest > this.maxGapSeconds) {
      await new Promise<void>((resolve) => this.waiters.push({ timestamp, resolve }));
    }
  }

  /** Removes a finished track, so that the others no longer wait for it. */
  close(track: string): void {
    this.positions.delete(track);
    this.release();
  }

  /** Lets every producer continue from now on, for example to observe a cancellation. */
  releaseAll(): void {
    this.released = true;
    for (const waiter of this.waiters) waiter.resolve();
    this.waiters = [];
  }

  private release(): number {
    let slowest = Infinity;
    for (const position of this.positions.values()) slowest = Math.min(slowest, position);
    this.waiters = this.waiters.filter((waiter) => {
      if (waiter.timestamp - slowest <= this.maxGapSeconds) {
        waiter.resolve();
        return false;
      }
      return true;
    });
    return slowest;
  }
}
