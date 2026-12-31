// Run with a local Playwright Chromium. All pages are synthetic, including both origins.
// No connection to the meeting service or microphone. Test host is private to this profile.
const { chromium }=require('playwright-core')
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),assert=require('node:assert/strict')

const fixture=process.env.VX_FIXTURE
const telemost=process.env.VX_TELEMOST==='1'
const testTab=!!fixture && process.env.VX_TEST_TAB==='1'
const folder=fixture?path.join(fixture,'Connect/VoXcribe Connect'):path.resolve(__dirname,'../Browser/Chrome')
const id=require('crypto').createHash('sha256').update(Buffer.from(require(folder+'/manifest.json').key,'base64')).digest('hex').slice(0,32).replace(/./g,x=>String.fromCharCode(97+parseInt(x,16)))
assert.equal(id,'mhimmafgmladelmookcmbnjcpcbeaehk')
const root=fs.mkdtempSync(path.join(os.tmpdir(),'vx-profile-'))
fs.mkdirSync(root+'/NativeMessagingHosts')
const helper=root+'/testhost'
fs.writeFileSync(helper,'#!'+process.execPath+'\n'+String.raw`
const fs=require('fs')
const log=__dirname+'/meter'
let pending=Buffer.alloc(0)
process.stdin.on('data',chunk=>{
  pending=Buffer.concat([pending,chunk])
  while(pending.length>=4 && pending.length>=4+pending.readUInt32LE()){
    const n=pending.readUInt32LE()
    const d=JSON.parse(pending.subarray(4,4+n));pending=pending.subarray(4+n)
    if (d.telemostEnabled && d.type!=='status' && d.site!=='telemost.yandex.ru|telemost.yandex.ru') throw Error('Wrong provider')
    if (d.type==='video') fs.appendFileSync(log,JSON.stringify(['video',d.kind,d.id,!!d.done])+'\n')
    if (d.type==='pcm'){
      const bytes=Buffer.from(d.pcm,'base64')
      const x=new Int16Array(bytes.buffer,bytes.byteOffset,bytes.byteLength/2)
      let crosses=0
      for(let i=1;i<x.length;i++) if(x[i-1]<0 && x[i]>=0) crosses++
      fs.appendFileSync(log,JSON.stringify([d.id,Math.round(crosses*48000/x.length),d.time])+'\n')
    } else if (d.type==='room') fs.appendFileSync(log,JSON.stringify(['roster',d.people.map(p=>p.name),d.backend])+'\n')
    else if(d.type==='end') fs.appendFileSync(log,'["end"]\n')
    const data=Buffer.from(JSON.stringify({n:d.n,state:'recording',own:true,token:'test',meeting:true,video:d.telemostEnabled?{sources:['screen','cameras','mine'],fps:10,quality:720}:undefined}))
    const header=Buffer.alloc(4)
    header.writeUInt32LE(data.length)
    process.stdout.write(Buffer.concat([header,data]))
  }
})
`,{mode:0o700})
const name='app.voxcribe.connect'
fs.writeFileSync(root+'/NativeMessagingHosts/'+name+'.json',JSON.stringify({name,description:'Test',type:'stdio',path:helper,allowed_origins:['chrome-extension://'+id+'/']}))
if(fixture)fs.copyFileSync(path.join(fixture,'NativeMessagingHosts',name+'.json'),path.join(root,'NativeMessagingHosts',name+'.json'))
async function run(){
  const unpacked=fixture||telemost?path.join(root,'unpacked'):folder
  const args=['--disable-extensions-except='+unpacked,'--load-extension='+unpacked,'--autoplay-policy=no-user-gesture-required','--mute-audio']
  // Test permission is confined to this fresh Chromium profile and synthetic meeting.
  if(testTab) args.push('--allowlisted-extension-id='+id)
  const manifest=require(folder+'/manifest.json')
  if (telemost && !fixture) {
    fs.cpSync(folder,unpacked,{recursive:true})
    const matches=['https://telemost.yandex.ru/*']
    manifest.host_permissions=matches
    for(const entry of [...manifest.content_scripts,...manifest.web_accessible_resources]) {
      entry.matches=matches
      if(entry.world==='MAIN') entry.js=['video.js','telemost.js','adapter.js']
    }
    fs.writeFileSync(unpacked+'/manifest.json',JSON.stringify(manifest))
  }
  if (fixture && !telemost) {
    // Simulate a reload-capable worker with a lower version. Hold the initial
    // probe until its unpacked directory has been upgraded by the fixture.
    fs.cpSync(folder,unpacked,{recursive:true})
    const worker=fs.readFileSync(unpacked+'/worker.js','utf8')
    fs.writeFileSync(unpacked+'/manifest.json',JSON.stringify({...manifest,version:'1.5.0'}))
    fs.writeFileSync(unpacked+'/worker.js',worker.replace('async function probe() {',
      'async function probe() { if(!globalThis.probeReady) return;'))
  }
  if (fixture && telemost) fs.cpSync(folder,unpacked,{recursive:true})
  const context=await chromium.launchPersistentContext(root,{channel:'chromium',headless:true,args})
  try {
    if (fixture && !telemost) {
      const old=context.serviceWorkers()[0] || await context.waitForEvent('serviceworker')
      assert.equal(await old.evaluate(()=>chrome.runtime.getManifest().version),'1.5.0')
      // Chromium accepts --load-extension on startup but requires developer
      // mode for later unpacked reloads, just like a real Connect installation.
      const settings=await context.newPage()
      await settings.goto('chrome://extensions/')
      const dev=settings.locator('extensions-toolbar #devMode')
      if (!await dev.evaluate(el=>el.checked)) await dev.click()
      await settings.close()
      fs.renameSync(unpacked,unpacked+'-previous')
      fs.cpSync(folder,unpacked,{recursive:true})
      const next=context.waitForEvent('serviceworker',{timeout:10000})
      await old.evaluate(()=>{globalThis.probeReady=true; void probe()})
      const active=await next
      assert.equal(await active.evaluate(()=>chrome.runtime.getManifest().version),manifest.version)
      console.log('PASS Chrome reloaded only the updated Connect worker',manifest.version)
    }
    const pageHost=new URL(manifest.host_permissions[0]).host
    const server=new URL(manifest.content_scripts[0].matches[0]).host
    const page=context.pages()[0]||await context.newPage()
    page.on('pageerror',err=>console.error(err.message))
    await context.route('**/*',route=>{
      const url=new URL(route.request().url())
      if(url.protocol==='chrome-extension:') return route.continue()
      if(telemost && url.host==='telemost.yandex.ru') return route.fulfill({contentType:'text/html',
        body:url.pathname==='/test' ? '<iframe src="/room"></iframe>' : '<body>Test</body>'})
      if(pageHost!==server && url.host===pageHost)return route.fulfill({contentType:'text/html',body:'<iframe allow="autoplay" src="https://'+server+'/room"></iframe>'})
      if(url.host===server)return route.fulfill({contentType:'text/html',body:'<body>Test</body>'})
      return route.abort()
    })
    if (telemost) {
      await page.goto('https://telemost.yandex.ru/test')
      const frame=page.frames().find(f=>new URL(f.url()).pathname==='/room')
      const rows=()=>fs.existsSync(root+'/meter') ? fs.readFileSync(root+'/meter','utf8').trim().split('\n').filter(Boolean).map(x=>JSON.parse(x)) : []
      await frame.evaluate(()=>{
        // Exercise the real content scripts, worklet, encoder and worker.
        // Only the WebRTC endpoints and meeting DOM are synthetic.
        const pc=new RTCPeerConnection()
        const ctx=new AudioContext()
        function tone(hz) {
          const osc=ctx.createOscillator(), dst=ctx.createMediaStreamDestination()
          osc.frequency.value=hz
          osc.connect(dst)
          osc.start()
          return dst.stream.getAudioTracks()[0]
        }
        function video() {
          const c=document.createElement('canvas'), g=c.getContext('2d')
          c.width=320;c.height=240
          setInterval(()=>{if(window.stall) return;g.fillStyle='hsl('+(Date.now()%360)+' 60% 50%)';g.fillRect(0,0,320,240)},70)
          return c.captureStream(12).getVideoTracks()[0]
        }
        const rx=[tone(440),tone(880),video(),video()]
        const tx=[tone(220),video()]
        Object.defineProperty(pc,'connectionState',{value:'connected'})
        pc.getReceivers=()=>rx.map(track=>({track}))
        pc.getSenders=()=>tx.map(track=>({track}))
        window.fixturePC=pc
        document.body.innerHTML='<button data-testid="mute-audio" title="Выключить микрофон"></button>'
        rx.forEach((track,i)=>{
          const tile=document.createElement('div')
          tile.className=i===3?'itemDisplay_test':'itemDevices_test'
          tile.textContent='Test '+i
          const el=document.createElement(track.kind)
          el.srcObject=new MediaStream([track])
          el.autoplay=el.muted=true
          tile.append(el)
          document.body.append(tile)
        })
      })
      await page.waitForTimeout(900)
      assert.equal(rows().length,0)
      await frame.evaluate(()=>{document.body.append(Object.assign(document.createElement('button'),{title:'Выйти из встречи'}))})
      await page.waitForTimeout(3500)
      if(!fixture) {
        const all=rows()
        for(const [key,hz] of [['self',220],['r-voice-1',440],['r-voice-2',880]]) {
          assert(all.filter(x=>x[0]===key && Math.abs(x[1]-hz)<30).length>10,key)
        }
        for(const kind of ['cameras','screen','mine']) assert(all.some(x=>x[0]==='video' && x[1]===kind && !x[3]),kind)
      }
      await frame.evaluate(()=>{
        document.querySelector('button').title='Включить микрофон'
        document.querySelector('.itemDisplay_test').remove()
      })
      const from=rows().length
      await page.waitForTimeout(900)
      if(!fixture) assert(rows().slice(from).some(x=>x[0]==='video' && x[1]==='screen' && x[3]))
      const muted=rows().length
      await page.waitForTimeout(700)
      if(!fixture) assert(!rows().slice(muted).some(x=>x[0]==='self'))
      if(!fixture) assert(rows().slice(muted).some(x=>x[0]==='r-voice-2'))
      await frame.evaluate(()=>{window.stall=true})
      await page.waitForTimeout(3100)
      if(!fixture) assert(rows().slice(muted).some(x=>x[0]==='video' && x[1]==='cameras' && x[3]))
      const gap=rows().length
      await frame.evaluate(()=>{window.stall=false})
      await page.waitForTimeout(1550)
      if(!fixture) assert(rows().slice(gap).some(x=>x[0]==='video' && x[1]==='cameras' && !x[3]))
      await frame.evaluate(()=>document.querySelector('button:last-child').remove())
      await page.waitForTimeout(950)
      if(fixture) return
      assert(rows().some(x=>x[0]==='end'))
      console.log('PASS Telemost prejoin, three independent voices, mute, local/remote cameras, screen removal, frame gaps, resume and exit')
      return
    }
    let popup
    if(fixture) {
      popup=await context.newPage()
      await popup.goto('chrome-extension://'+id+'/popup.html')
      await popup.waitForFunction(()=>document.getElementById('app').classList.contains('online'))
      assert(await popup.locator('#record').isDisabled())
    }
    if(testTab) await page.bringToFront()
    await page.goto('https://'+pageHost+'/test')
    const frame=page.frames().find(f=>new URL(f.url()).host===server)
    if (!fixture) {
      // Encode a Retina-sized synthetic tab without permission to capture any real tab.
      const [width,height]=await frame.evaluate(async()=>{
        const canvas=document.createElement('canvas')
        canvas.width=4112
        canvas.height=2400
        const ctx=canvas.getContext('2d')
        const [track]=canvas.captureStream(15).getVideoTracks()
        let timer,encoder
        try {
          return await new Promise((resolve,reject)=>{
            timer=setTimeout(()=>reject(Error('Missing tab key frame')),8000)
            encoder=VoXcribeVideo(frame=>{
              if (frame.key && frame.avcc && frame.bytes) resolve([frame.width,frame.height])
            },()=>reject(Error('Tab encoder failed')))
            encoder.sync([{kind:'tab',id:'tab',track}],{quality:0,fps:15})
            ctx.fillRect(0,0,canvas.width,canvas.height)
          })
        } finally {
          clearTimeout(timer)
          encoder?.close()
          track.stop()
        }
      })
      assert(width>0 && height>0 && width<=4112 && height<=2400)
      assert(Math.abs(width/height-4112/2400)<0.005)
      console.log('PASS Retina tab key frame',width,height)
    }
    await frame.evaluate(solo=>{
      const c=new AudioContext()
      function person(id,f) {
        const dest=c.createMediaStreamDestination(), osc=c.createOscillator()
        osc.frequency.value=f;osc.connect(dest);osc.start()
        const track=dest.stream.getAudioTracks()[0]
        const video=[]
        if (solo) {
          for (const type of id==='Anna'?['camera','desktop']:['camera']) {
            const canvas=document.createElement('canvas')
            canvas.width=type==='desktop'?1600:320
            canvas.height=type==='desktop'?900:180
            const ctx=canvas.getContext('2d')
            const videoTrack=canvas.captureStream(15).getVideoTracks()[0]
            setInterval(()=>{
              ctx.fillStyle=id==='Ivan'?'blue':id==='Anna'?'red':'green'
              ctx.fillRect(0,0,canvas.width,canvas.height)
              ctx.fillStyle='white'
              ctx.fillText(String(performance.now()),10,40)
            },65)
            video.push({getType:()=>'video',getVideoType:()=>type,getTrack:()=>videoTrack,
              isMuted:()=>false,getParticipantId:()=>id})
          }
        }
        const p={muted:false,getId:()=>id,getDisplayName:()=>id,getTracks:()=>[t,...video]}
        const t={getType:()=>'audio',getTrack:()=>track,isMuted:()=>p.muted,getParticipantId:()=>id}
        return p
      }
      window.a=person('Anna',440);window.b=person('Ivan',880);window.mine=person('me',220)
      window.dominant='Anna'
      window.joined=true
      window.solo=solo
      window.APP={conference:{_room:{getRole:()=>'moderator',getName:()=>'%D0%A2%D0%B5%D1%81%D1%82',isJoined:()=>window.joined,
        getDominantSpeaker:()=>window.dominant,getLocalTracks:()=>mine.getTracks(),getParticipants:()=>window.solo?[]:[a,b]}}}
    },!!fixture)
    if(fixture) {
      await popup.waitForFunction(()=>document.getElementById('record').classList.contains('stop') &&
        document.getElementById('info').textContent.includes('Тест'))
      await page.waitForTimeout(400)
      await frame.evaluate(()=>{
        window.solo=false
        const excluded='must-not-export'
        APP.store={getState:()=>({'features/base/conference':{subject:'План / отдела',password:excluded,token:excluded}})}
      })
      await popup.waitForFunction(()=>document.getElementById('info').textContent.includes('План отдела'))
      // Wait for the second stop. The first one briefly enables manual start too.
      const ready=path.join(fixture,'manual-ready')
      for (let i=0;i<150 && !fs.existsSync(ready);i++) await page.waitForTimeout(100)
      assert(fs.existsSync(ready))
      await popup.waitForFunction(()=>!document.getElementById('record').disabled &&
        !document.getElementById('record').classList.contains('stop'))
      await popup.locator('#record').click()
      await popup.waitForFunction(()=>document.getElementById('record').classList.contains('stop'))
      const worker=context.serviceWorkers()[0]
      if(testTab) {
        await page.bringToFront()
        await page.waitForTimeout(1000)
        await frame.evaluate(()=>{window.dominant='Ivan'})
        await page.waitForTimeout(1100)
        // Start on a still slide, then verify a later frame from the moving page.
        await page.evaluate(()=>{
          const clock=document.createElement('div')
          document.body.append(clock)
          setInterval(()=>clock.textContent=String(performance.now()),100)
        })
        await page.waitForTimeout(8200)
        assert(await worker.evaluate(()=>!!current?.tabSize && !current.tabIssue && current.capturing))
        assert((await popup.locator('#tabStatus').textContent()).includes('Идёт запись вкладки'))
        console.log('PASS tab capture beyond startup timeout with a stale performance origin')
      } else {
        // An extension page opened by the test is not an invocation of the toolbar action.
        // Chrome denies tabCapture, but the other selected video and audio must continue.
        const denied=async()=>{
          for (let i=0;i<50 && !await worker.evaluate(()=>current?.tabIssue==='access');i++) {
            await page.waitForTimeout(50)
          }
          assert(await worker.evaluate(()=>current.tabIssue==='access' && !current.session && !!current.token))
        }
        await denied()
        await popup.locator('#pause').click()
        await popup.waitForFunction(()=>document.getElementById('pause').textContent==='Продолжить')
        assert(await worker.evaluate(()=>!current.token && !current.session && !current.tabIssue))
        await popup.locator('#pause').click()
        await popup.waitForFunction(()=>document.getElementById('pause').textContent==='Пауза')
        await denied()
        console.log('PASS tab capture attempted at start and resume, no access without user action')
        await page.waitForTimeout(1000)
        await frame.evaluate(()=>{window.dominant='Ivan'})
        await page.waitForTimeout(1300)
        assert((await popup.locator('#tabStatus').textContent()).includes('значок'))
      }
      const token=await worker.evaluate(()=>current.token)
      fs.writeFileSync(path.join(fixture,'toggle-video'),'')
      const restored=path.join(fixture,'video-restored')
      for(let i=0;i<120 && !fs.existsSync(restored);i++) await page.waitForTimeout(100)
      assert(fs.existsSync(restored),'Live video sources did not return')
      assert.equal(await worker.evaluate(()=>current.token),token)
      console.log('PASS stable audio token after toggling video')
    } else await page.waitForTimeout(3400)
    await frame.evaluate(()=>{a.muted=true})
    await page.waitForTimeout(850)
    if(fixture){
      await page.close()
      await popup.waitForTimeout(1400)
      return
    }
    const before=fs.existsSync(root+'/meter')?fs.readFileSync(root+'/meter','utf8').length:0
    await page.waitForTimeout(1350)
    await frame.evaluate(()=>{window.joined=false})
    await page.waitForTimeout(900)
    const all=fs.readFileSync(root+'/meter','utf8')
    const read=s=>s.trim().split('\n').filter(Boolean).map(x=>JSON.parse(x))
    const rows=read(all)
    console.log(rows.filter(x=>x[0]==='roster').at(-1))
    for(const [key,hz] of [['self',220],['r-Anna',440],['r-Ivan',880]]){
      const packets=rows.filter(x=>x[0]===key&&Math.abs(x[1]-hz)<30)
      assert.ok(packets.length>=12,key+' '+packets.length)
      console.log(key,packets.length,'packets at',hz,'Hz')
    }
    const after=read(all.slice(before))
    assert(!after.some(x=>x[0]==='r-Anna'))
    assert(after.some(x=>x[0]==='r-Ivan'))
    assert(after.some(x=>x[0]==='end'))
    console.log('PASS mute, independent tracks and leave')
  }finally{await context.close()}
}
run().catch(e=>{console.error(e);process.exitCode=1}).finally(()=>fs.rmSync(root,{recursive:true,force:true}))
