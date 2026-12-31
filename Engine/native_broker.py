"""Route skill actions through the native app's explicitly granted data folder."""
import asyncio,functools,inspect,json,os,subprocess,time,uuid
from pathlib import Path
from common import ROOT,STORAGE,save

INBOX=ROOT/'.runtime/native-inbox'

def request_native(action,arguments):
    app=Path(STORAGE['native_app'])
    INBOX.mkdir(parents=True,exist_ok=True,mode=0o700)
    request_id=uuid.uuid4().hex
    request=INBOX/(request_id+'.request.json');reply=INBOX/(request_id+'.reply.json')
    save(request,{'id':request_id,'action':action,'arguments':arguments})
    running=False
    try:
        import psutil
        marker=json.loads((ROOT/'.runtime/native-agent.json').read_text())
        running=str(app) in psutil.Process(marker['pid']).exe()
    except Exception:pass
    if not running:
        subprocess.run(['/usr/bin/open','-g','-j','-b','io.github.onepixel04.meetingnotes','--args','--background-agent'],check=True,capture_output=True)
    for _ in range(240):
        if reply.exists():
            result=json.loads(reply.read_text());reply.unlink(missing_ok=True)
            if result.get('error'):raise RuntimeError(result['error'])
            return result['result']
        time.sleep(.25)
    raise RuntimeError('App 未响应。请打开会议记录 App，并确认资料库目录权限后重试。')

def native_routed(function):
    @functools.wraps(function)
    async def wrapper(*args,**kwargs):
        if STORAGE.get('native_app') and os.environ.get('MEETING_NATIVE_BROKER')!='1':
            bound=inspect.signature(function).bind(*args,**kwargs);bound.apply_defaults()
            return await asyncio.to_thread(request_native,function.__name__,dict(bound.arguments))
        return await function(*args,**kwargs)
    return wrapper
