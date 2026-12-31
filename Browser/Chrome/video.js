// Shared by the meeting frame and the private offscreen document. Only the latter sees tab pixels.
globalThis.VoXcribeVideo = function (send, failed) {
  const streams = new Map()
  const read = fn => { try { return fn() } catch {} }
  function base64(bytes) {
    let s = ''
    for (let i=0; i<bytes.length; i+=8192) s+=String.fromCharCode(...bytes.subarray(i,i+8192))
    return btoa(s)
  }

  function stop(key) {
    const item=streams.get(key)
    if (!item) return
    streams.delete(key)
    item.reader?.cancel().catch(()=>{})
    if (item.encoder?.state==='configured') item.encoder.close()
    send({...item.info,done:true})
  }

  function start(key, source, config) {
    const {kind,id,track}=source
    const info={kind,id,stream:crypto.randomUUID(),generation:config.generations?.[kind]??0}
    const item={info,track,seq:0,due:0,source}
    streams.set(key,item)
    const current=()=>streams.get(key)===item
    function error() {
      if (!current()) return
      stop(key)
      failed(kind)
    }
    function output(chunk, meta) {
      if (!current()) return
      const desc=meta.decoderConfig?.description
      if (desc) item.avcc=base64(new Uint8Array(desc))
      const bytes=new Uint8Array(chunk.byteLength)
      chunk.copyTo(bytes)
      const header={...info,seq:item.seq++,time:chunk.timestamp/1000,key:chunk.type==='key',
        width:item.width,height:item.height}
      // Keep each message below the native bridge's 128 KiB limit, including JSON and base64.
      for (let pos=0;pos<bytes.length;pos+=65536) {
        send({...header,part:pos/65536,last:pos+65536>=bytes.length,
          avcc:!pos && header.key ? item.avcc : undefined,
          bytes:base64(bytes.subarray(pos,pos+65536))})
      }
    }
    async function configure(w,h) {
      // Probe the actual AVC encoder before showing a recording indicator. Retina tabs
      // can exceed its frame size limit even at 15 fps. Keep the original aspect ratio.
      let previous=''
      for (const quality of [config.quality,2160,1080,720]) {
        if (config.quality && quality>config.quality) continue
        const scale=quality ? Math.min(1,quality/Math.min(w,h),quality*16/9/Math.max(w,h)) : 1
        const width=Math.max(2,2*Math.floor(w*scale/2))
        const height=Math.max(2,2*Math.floor(h*scale/2))
        if (previous===width+'x'+height) continue
        previous=width+'x'+height
        const blocks=Math.ceil(width/16)*Math.ceil(height/16)
        const settings={codec:blocks>8704?'avc1.420034':'avc1.42002a',
          width,height,framerate:config.fps,latencyMode:'realtime',avc:{format:'avc'},
          bitrate:Math.round(Math.min(18000000,Math.max(240000,width*height*config.fps*0.13)))}
        const support=await VideoEncoder.isConfigSupported(settings).catch(()=>null)
        if (!current()) return
        if (!support?.supported) continue
        item.width=width
        item.height=height
        item.encoder=new VideoEncoder({output,error})
        item.encoder.configure(settings)
        return
      }
      throw Error('Unsupported AVC frame size')
    }
    async function encode(frame,source) {
      // Pace frames on a monotonic clock. Swift checks capture time against the
      // wall clock, which can diverge from a long-lived document's origin after sleep.
      const now=performance.now()
      if (now < item.due-1 || item.encoder?.encodeQueueSize>2) return
      const capturedAt=Date.now()
      const w=frame.displayWidth,h=frame.displayHeight
      if (!w || !h) return
      if (!item.encoder) {
        item.setup??=configure(w,h)
        await item.setup
        if (!current() || item.source!==source) return
      }
      const {width,height}=item
      let pixels=frame
      // Letterbox source changes (including portrait cameras) on the same speaker timeline.
      if (Math.abs(w/h-width/height)>0.01) {
        item.canvas??=new OffscreenCanvas(width,height)
        const ctx=item.canvas.getContext('2d',{alpha:false})
        const s=Math.min(width/w,height/h)
        ctx.fillStyle='black'
        ctx.fillRect(0,0,width,height)
        ctx.drawImage(frame,(width-w*s)/2,(height-h*s)/2,w*s,h*s)
        pixels=item.canvas
      }
      const sample=new VideoFrame(pixels,{timestamp:capturedAt*1000})
      try {
        const keyFrame=!item.keyAt || now-item.keyAt>=2000
        item.encoder.encode(sample,{keyFrame})
        if (keyFrame) item.keyAt=now
        const period=1000/config.fps
        item.due=(now-item.due>period ? now : item.due)+period
      } finally { sample.close() }
    }
    item.replace=async next=>{
      item.reader?.cancel().catch(()=>{})
      item.track=next.track
      item.source=next
      item.keyAt=0
      let reader
      try {
        reader=item.reader=new MediaStreamTrackProcessor({track:next.track,maxBufferSize:1}).readable.getReader()
        while(current() && item.reader===reader) {
          const {done,value}=await reader.read()
          if (done) break
          try {
            const live=item.source
            if (current() && item.reader===reader && next.track.enabled && !next.track.muted &&
                next.track.readyState==='live' && (!live.jitsi || read(()=>!live.jitsi.isMuted())) &&
                (!live.valid || live.valid())) {
              item.lastFrame=performance.now()
              await encode(value,next)
            }
          } finally { value.close() }
        }
      } catch { if (next===item.source) error() }
      if (next===item.source && current()) stop(key)
    }
    item.replace(source)
  }
  return {
    sync(sources,config) {
      const wanted=new Map(sources.map(s=>[s.kind+':'+s.id,s]))
      for (const [key,item] of streams) {
        const generation=config.generations?.[item.info.kind]??0
        // Telemost can keep a live receiver long after frames stop arriving.
        const stalled=item.source.splitOnGap && item.lastFrame!=null && performance.now()-item.lastFrame>2000
        if (stalled || !wanted.has(key) || item.info.generation!==generation) stop(key)
      }
      for (const [key,s] of wanted) {
        const item=streams.get(key)
        if (!item) start(key,s,config)
        else if (item.track!==s.track) item.replace(s)
        else if (s.splitOnGap) item.source=s
      }
    },
    close() { for (const key of streams.keys()) stop(key) }
  }
}
