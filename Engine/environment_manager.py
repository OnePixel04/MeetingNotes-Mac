"""Owned, online-only environment repair. Runs on the App's managed Python (stdlib only)."""
import argparse,contextlib,fcntl,hashlib,importlib.metadata,json,os,signal,subprocess,sys,tarfile,time,uuid
from pathlib import Path
from urllib.request import Request,urlopen
from urllib.error import HTTPError

PRODUCT='io.github.onepixel04.meetingnotes'
MODULES=['common.py','archive.py','backend.py','worker.py','mcp_server.py','native_broker.py','app_bridge.py','lm_summary.py','record_lifecycle.py']
CHECK_CODE="""import json,importlib.metadata,subprocess
errors=[]
for name in ['mlx','mlx-qwen3-asr','sherpa-onnx','fastapi','mcp','httpx','jsonschema','imageio-ffmpeg']:
 try:importlib.metadata.version(name)
 except Exception:errors.append(name+' 未安装')
if not errors:
 try:
  from mlx_qwen3_asr import Session,ForcedAligner
  import sherpa_onnx,soundfile,imageio_ffmpeg
  subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(),'-version'],check=True,capture_output=True,timeout=10)
 except Exception as exc:errors.append(str(exc))
print(json.dumps({'runtime_ok':not errors,'errors':errors},ensure_ascii=False))
"""

def emit(stage,progress=None,detail=''):
    print(json.dumps({'stage':stage,'progress':progress,'detail':detail},ensure_ascii=False),flush=True)

def digest(path):
    with Path(path).open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()

def atomic_json(path,value):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    tmp=path.with_name('.'+path.name+'.'+uuid.uuid4().hex)
    tmp.write_text(json.dumps(value,ensure_ascii=False,indent=2));os.chmod(tmp,0o600);tmp.replace(path)

def safe_child(root,relative):
    rel=Path(relative)
    if rel.is_absolute() or '..' in rel.parts or not rel.parts:raise ValueError('无效的环境文件路径')
    result=root/rel
    if not result.resolve().is_relative_to(root.resolve()):raise ValueError('环境路径指向专属目录之外')
    if any((root/Path(*rel.parts[:i])).is_symlink() for i in range(1,len(rel.parts)+1)):
        raise ValueError('环境文件含外部链接，请先核对目录')
    return result

def runtime_check(python):
    try:
        r=subprocess.run([str(python),'-c',CHECK_CODE],capture_output=True,text=True,timeout=45)
        if r.returncode:return {'runtime_ok':False,'errors':[(r.stderr or r.stdout)[-1500:]]}
        return json.loads(r.stdout.strip().splitlines()[-1])
    except Exception as e:return {'runtime_ok':False,'errors':[str(e)]}

def portable_runtime(root):
    p=root/'.venv/bin/python'
    try:
        r=subprocess.run([str(p),'-c','import sys;print(sys.base_prefix)'],capture_output=True,text=True,timeout=5)
        return r.returncode==0 and Path(r.stdout.strip()).resolve().is_relative_to((root/'.python').resolve())
    except Exception:return False

class Installer:
    def __init__(self,root,resources,python=None,allow_http_test=False):
        self.root=Path(root).expanduser().absolute();self.resources=Path(resources).absolute()
        self.python=Path(python or sys.executable);self.allow_http_test=allow_http_test
        self.manifest=json.loads((self.resources/'environment-manifest.json').read_text())
        self.cancelled=False;self.child=None
    def own(self):
        marker=self.root/'.runtime/environment-owner.json'
        if self.root.is_symlink():raise ValueError('专属环境目录不能是符号链接')
        if marker.exists():
            if json.loads(marker.read_text()).get('product')!=PRODUCT:raise ValueError('该目录不属于会议记录 App')
        elif self.root.exists() and any(self.root.iterdir()):
            if not ((self.root/'app_bridge.py').is_file() and (self.root/'model-manifest.json').is_file()):
                raise ValueError('目标目录已有其他文件，不能作为环境目录')
        self.root.mkdir(parents=True,exist_ok=True,mode=0o700)
        atomic_json(marker,{'product':PRODUCT,'schema':1})
    def stop(self,*_):
        self.cancelled=True
        if self.child and self.child.poll() is None:
            with contextlib.suppress(ProcessLookupError):os.killpg(self.child.pid,signal.SIGTERM)
    def guard(self):
        if self.cancelled:raise InterruptedError('已取消，已下载部分将保留供下次继续')
    def run(self,args,env=None,stage="安装运行组件"):
        self.guard();self.child=subprocess.Popen([str(x) for x in args],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,env=env,start_new_session=True)
        tail=[];downloaded=0;installed=0
        for line in self.child.stdout:
            self.guard();tail.append(line);tail=tail[-40:]
            text=line.strip()
            if text.startswith('Downloaded '):
                downloaded+=1;emit(stage,None,f'已下载 {downloaded} 个组件，正在准备其余内容')
            elif text.startswith('Downloading '):emit(stage,None,'正在联网下载转写与音频组件，请稍候')
            elif text.startswith('+ '):
                installed+=1
                if installed%10==0:emit(stage,None,f'已安装 {installed} 个组件')
            elif '"smoke_ok": true' in text:emit('短音频验证通过',1,'文字、时间对齐与发言人组件均可运行')
            elif 'All installed packages are compatible' in text:emit(stage,None,'组件依赖兼容性检查通过')
        code=self.child.wait();self.child=None;self.guard()
        if code:raise RuntimeError('安装命令未完成：'+''.join(tail)[-1800:])
    def fetch(self,item):
        target=safe_child(self.root,item['path']);target.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
        if target.is_file() and target.stat().st_size==item['bytes'] and digest(target)==item['sha256']:return
        partial=safe_child(self.root,item['path']+'.part')
        for url in item['urls']:
            if not self.allow_http_test and not url.startswith('https://'):raise ValueError('下载源必须使用 HTTPS')
            for attempt in range(3):
                self.guard()
                offset=partial.stat().st_size if partial.exists() else 0
                if offset>=item['bytes']:partial.unlink();offset=0
                headers={'User-Agent':'MeetingNotes/2.0','Accept-Encoding':'identity'}
                if offset:headers['Range']=f'bytes={offset}-'
                try:
                    with urlopen(Request(url,headers=headers),timeout=25) as response:
                        if not self.allow_http_test and not response.url.startswith('https://'):raise ValueError('下载源跳转到了不安全的地址')
                        status=getattr(response,'status',200)
                        if status==206:
                            content_range=response.headers.get('Content-Range','')
                            if not content_range.startswith(f'bytes {offset}-'):raise ValueError('下载续传范围不匹配')
                        elif status==200:offset=0
                        else:raise ValueError('下载源返回异常状态')
                        written=offset;last=0
                        with partial.open('ab' if offset else 'wb') as out:
                            while True:
                                self.guard();chunk=response.read(1024*1024)
                                if not chunk:break
                                out.write(chunk);written+=len(chunk)
                                if written>item['bytes']:raise ValueError('下载大小超出模型清单')
                                if time.monotonic()-last>0.25:
                                    emit('下载模型',written/item['bytes'],f"{item['path'].split('/')[-1]} · {written/1e6:.1f} / {item['bytes']/1e6:.1f} MB")
                                    last=time.monotonic()
                    if partial.stat().st_size!=item['bytes']:raise ValueError('下载尚未完整，将继续重试')
                    emit('校验下载文件',None,item['path'].split('/')[-1])
                    if digest(partial)!=item['sha256']:
                        partial.unlink();raise ValueError('文件校验失败，正在重新下载')
                    partial.replace(target);return
                except InterruptedError:raise
                except Exception as exc:
                    last_error=exc
                    emit('下载重试',None,f"{item['path'].split('/')[-1]}：第 {attempt+1} 次 · {str(exc)[:120]}")
        raise RuntimeError('下载失败，可稍后继续：'+str(last_error))
    def models(self):
        for item in self.manifest['artifacts']:
            self.guard();self.fetch(item)
        archive=self.root/'models/segmentation.tar.bz2'
        with tarfile.open(archive) as tar:
            allowed={x['path'].removeprefix('models/') for x in self.manifest['files'] if x['path'].startswith('models/sherpa-onnx-pyannote-segmentation-3-0/')}
            for member in tar.getmembers():
                if member.name not in allowed:continue
                if not member.isfile():raise ValueError('模型压缩包包含异常文件')
                dest=safe_child(self.root,'models/'+member.name);dest.parent.mkdir(parents=True,exist_ok=True)
                wanted=next(x for x in self.manifest['files'] if x['path']=='models/'+member.name)
                if member.size!=wanted['bytes']:raise ValueError('模型解压大小与清单不符')
                if dest.is_file() and dest.stat().st_size==wanted['bytes'] and digest(dest)==wanted['sha256']:continue
                source=tar.extractfile(member)
                with dest.open('wb') as out:
                    while block:=source.read(1024*1024):self.guard();out.write(block)
        for n,item in enumerate(self.manifest['files']):
            self.guard();p=safe_child(self.root,item['path'])
            emit('校验模型完整性',n/len(self.manifest['files']),item['path'].split('/')[-1])
            if not p.is_file() or p.stat().st_size!=item['bytes'] or digest(p)!=item['sha256']:
                raise ValueError('模型文件校验未通过：'+item['path'])
    def environment(self,force=False):
        python=self.root/'.venv/bin/python'
        if not force and portable_runtime(self.root) and runtime_check(python)['runtime_ok']:return self.root/'.venv'
        uv=self.root/'.tools/uv'
        if not uv.is_file():raise RuntimeError('独立安装器尚未准备完成')
        candidate=self.root/'.environments'/('python312-'+uuid.uuid4().hex[:10])
        env={**os.environ,'UV_CACHE_DIR':str(self.root/'.cache/uv'),'UV_PYTHON_INSTALL_DIR':str(self.root/'.python'),'UV_PYTHON_BIN_DIR':str(self.root/'.tools'),'UV_NO_CONFIG':'1','UV_PYTHON_DOWNLOADS':'never'}
        emit('创建独立运行环境')
        self.run([uv,'venv','--python',self.python,'--no-project',candidate],env)
        emit('安装转写与音频组件')
        self.run([uv,'pip','install','--python',candidate/'bin/python','-r',self.resources/'requirements-lock.txt','--only-binary',':all:'],env)
        self.run([uv,'pip','check','--python',candidate/'bin/python'],env)
        check=runtime_check(candidate/'bin/python')
        if not check['runtime_ok']:raise RuntimeError('新环境自检未通过：'+'；'.join(check['errors']))
        return candidate
    def activate(self,candidate):
        current=self.root/'.venv'
        if candidate==current:return
        previous=self.root/'.previous';previous.mkdir(exist_ok=True)
        link=self.root/('.venv-new-'+uuid.uuid4().hex);link.symlink_to(candidate,target_is_directory=True)
        backup=None
        if current.exists() or current.is_symlink():
            backup=previous/('venv-'+uuid.uuid4().hex);current.rename(backup)
        try:link.replace(current)
        except Exception:
            if backup:backup.rename(current)
            raise
    def repair(self,force=False):
        self.own()
        marker=self.root/'.runtime/environment-operation.json'
        if marker.exists():
            owner=json.loads(marker.read_text());owner['worker_pid']=os.getpid();atomic_json(marker,owner)
        try:
            candidate=self.environment(force);self.models();self.guard()
            emit('验证真实转写与时间对齐',None,'使用内置本机合成的短音频验证，首次加载约需几十秒')
            self.run([candidate/'bin/python',self.resources/'environment_smoke.py','--runtime',self.root,'--sample',self.resources/'setup-sample.wav'],stage='验证真实转写与时间对齐')
            self.guard();self.activate(candidate)
            emit('环境已就绪',1,'运行组件与全部模型已校验，可开始转写')
            atomic_json(self.root/'.runtime/environment-verified.json',{'version':self.manifest['version'],'verified_at':time.time()})
        finally:
            if self.child and self.child.poll() is None:
                with contextlib.suppress(ProcessLookupError):os.killpg(self.child.pid,signal.SIGTERM)
                with contextlib.suppress(subprocess.TimeoutExpired):self.child.wait(timeout=5)

def main():
    ap=argparse.ArgumentParser();ap.add_argument('action',choices=['check','repair']);ap.add_argument('--runtime',required=True);ap.add_argument('--resources',required=True);ap.add_argument('--python');ap.add_argument('--force',action='store_true');a=ap.parse_args()
    if a.action=='check':
        print(json.dumps({**runtime_check(Path(a.runtime)/'.venv/bin/python'),'portable':portable_runtime(Path(a.runtime))},ensure_ascii=False));return
    installer=Installer(a.runtime,a.resources,a.python)
    signal.signal(signal.SIGTERM,installer.stop);signal.signal(signal.SIGINT,installer.stop)
    try:installer.repair(a.force)
    except Exception as exc:
        print(str(exc),file=sys.stderr,flush=True)
        emit('已取消' if isinstance(exc,InterruptedError) else '修复未完成',None,str(exc));raise SystemExit(130 if isinstance(exc,InterruptedError) else 1)
if __name__=='__main__':main()
