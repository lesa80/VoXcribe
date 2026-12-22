// Each packet starts on the shared AudioContext clock, including after a mute.
class Mono extends AudioWorkletProcessor {
  constructor() {
    super()
    this.buffer = new Int16Array(2048)
    this.used = 0
  }
  process(inputs) {
    const data = inputs[0]
    if (!data.length) return true
    for (let i = 0; i < data[0].length; ++i) {
      if (!this.used) this.start = currentFrame + i
      let x = 0
      for (const channel of data) x += channel[i]
      this.buffer[this.used++] = Math.round(32767 * Math.max(-1, Math.min(1,x / data.length)))
      if (this.used === this.buffer.length) {
        this.port.postMessage({frame:this.start, pcm:this.buffer}, [this.buffer.buffer])
        this.buffer = new Int16Array(2048)
        this.used = 0
      }
    }
    return true
  }
}
registerProcessor('voxcribe-mono', Mono)
