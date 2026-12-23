// No audio capture here. The tab keeps playing through Chrome as usual.
let running, expiry
function stop() {
  clearTimeout(expiry)
  const previous=running
  previous?.encoder?.close()
  running=null
  previous?.track?.stop()
}
function heartbeat() {
  clearTimeout(expiry)
  expiry=setTimeout(stop,4000)
}
async function start(msg) {
  stop()
  const {session,config,streamId}=msg
  const state=running={session}
  heartbeat()
  try {
    const stream=await navigator.mediaDevices.getUserMedia({audio:false,video:{mandatory:{
      // Request refresh frames even when the meeting shows a static slide.
      chromeMediaSource:'tab',chromeMediaSourceId:streamId,minFrameRate:1,maxFrameRate:config.fps,
      maxWidth:config.quality?Math.ceil(config.quality*16/9):7680,maxHeight:config.quality||4320
    }}})
    const [track]=stream.getVideoTracks()
    if (running!==state) {track.stop();return false}
    state.track=track
    function fail(reason) {
      if (running!==state) return
      stop()
      chrome.runtime.sendMessage({type:'tabEnded',session,issue:reason==='tab'?'encoder':'stopped'}).catch(()=>{})
    }
    track.onended=()=>fail()
    let pending=0
    state.encoder=VoXcribeVideo(frame=>{
      if (pending>=48 || running!==state) return
      pending++
      chrome.runtime.sendMessage({type:'tabFrame',session,frame})
        .then(ok=>{if (!ok) fail()},fail).finally(()=>{pending--})
    },fail)
    state.encoder.sync([{kind:'tab',id:'tab',track}],config)
    return true
  } catch { if (running===state) stop();return false }
}
chrome.runtime.onMessage.addListener((msg,sender,reply)=>{
  if (msg.target!=='capture' || sender.id!==chrome.runtime.id) return
  if (msg.type==='start') {start(msg).then(reply);return true}
  if (running?.session!==msg.session) return
  if (msg.type==='stop') stop()
  else if (msg.type==='ping') heartbeat()
  reply(true)
})
