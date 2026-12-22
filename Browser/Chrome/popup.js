const $=id=>document.getElementById(id)
let busy=false,pending
const tabErrors={
  access:'Нажмите значок VoXcribe Connect на вкладке встречи.',
  encoder:'Chrome не смог закодировать видео. Попробуйте 720p.',
  timeout:'Нет подтверждения от VoXcribe. Снова откройте расширение на вкладке встречи.',
  wrongTab:'Откройте VoXcribe Connect на вкладке встречи.',
  capture:'Chrome не дал доступ к вкладке. Заново откройте расширение на вкладке встречи.',
  stopped:'Захват прерван. Снова откройте расширение на вкладке встречи.'
}
async function refresh(type='status',meetingId) {
  if(busy) {
    if(type!=='status') pending={type,meetingId}
    return
  }
  busy=true
  try {
    const r=await chrome.runtime.sendMessage({type,meetingId})
    const online=r.state!=='offline'
    $('app').textContent=online?'VoXcribe запущен':'Нет связи'
    $('app').classList.toggle('online',online)
    $('show').textContent=online?'VoXcribe':'Открыть VoXcribe'
    const rec=['recording','paused'].includes(r.state)
    $('state').textContent=r.status
    $('clock').textContent=rec?[Math.floor(r.seconds/3600),Math.floor(r.seconds/60)%60,r.seconds%60].map(x=>String(x).padStart(2,'0')).join(':'):''
    $('info').textContent=r.meeting?(r.title?r.title+' · ':'')+'Потоков Jitsi: '+r.count+' · Резерв '+(r.backup?'вкл.':'выкл.'):''
    $('record').classList.toggle('stop',rec)
    $('record').disabled=!r.meetingId || (!rec && !r.canStart)
    $('record').textContent=rec?'Завершить запись':'Начать запись'
    $('record').onclick=()=>refresh(rec?'stop':'start',r.meetingId)
    $('pause').hidden=!rec
    $('pause').disabled=!r.meetingId
    $('pause').onclick=()=>refresh('pause',r.meetingId)
    $('pause').textContent=r.state==='paused'?'Продолжить':'Пауза'
    $('streams').disabled=!r.meeting
    $('tabStatus').hidden=!r.tabWanted
    $('tabStatus').textContent=r.tabLive?'Идёт запись вкладки · '+r.tabSize:
      r.tabPending?'Ждём подтверждения от VoXcribe…':
      tabErrors[r.tabIssue]||'Вкладка пока не записывается.'
  }catch{
    $('app').textContent=''
    $('state').textContent='Нет связи с VoXcribe'
    $('clock').textContent=$('info').textContent=''
    $('record').disabled=$('streams').disabled=true
    $('tabStatus').hidden=$('pause').hidden=true
  } finally {
    busy=false
    if(pending) {
      const next=pending
      pending=null
      refresh(next.type,next.meetingId)
    }
  }
}
for (const id of ['show','streams']) $(id).onclick=()=>refresh(id)
refresh('opened')
setInterval(()=>refresh(),1200)
