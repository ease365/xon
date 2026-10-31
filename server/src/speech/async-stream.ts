// Bounded, cancellable in-memory channels. Neither text nor PCM is logged.
export class AsyncStream<T> implements AsyncIterable<T> {
  private values: T[] = [];
  private wake?: () => void;
  private ended = false;
  private failure?: Error;
  constructor(private limit = 4096) {}
  push(value: T) {
    if (this.ended) return;
    if (this.values.length >= this.limit) throw new Error('speech_backpressure');
    this.values.push(value); this.wake?.(); this.wake = undefined;
  }
  close(error?: Error) { this.ended = true; this.failure ??= error; this.wake?.(); this.wake = undefined; }
  async *[Symbol.asyncIterator]() {
    while (true) {
      while (this.values.length) yield this.values.shift()!;
      if (this.failure) throw this.failure;
      if (this.ended) return;
      await new Promise<void>(resolve => { this.wake = resolve; });
    }
  }
}
