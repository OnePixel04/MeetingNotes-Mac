import os, subprocess, sys, time, uuid
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated
from fastapi import FastAPI, Header, HTTPException, Depends
from pydantic import BaseModel, Field
from common import ROOT, RUNTIME, JOBS, OUTPUT, INPUT, PORT, token, save, read_job, allowed_audio, queue_lock
from mcp_server import mcp

@asynccontextmanager
async def lifespan(app):
    (RUNTIME/'stopping').unlink(missing_ok=True)
    log = open(RUNTIME/'worker.log','a')
    worker = subprocess.Popen([sys.executable, str(ROOT/'worker.py')], cwd=ROOT,
                              stdout=log, stderr=log)
    app.state.worker = worker
    async with mcp.session_manager.run():
        yield
    worker.terminate()
    try: worker.wait(timeout=10)
    except subprocess.TimeoutExpired: worker.kill(); worker.wait()
    log.close()

def auth(authorization: Annotated[str | None, Header()] = None):
    import hmac
    if not authorization or not hmac.compare_digest(authorization, 'Bearer '+token()):
        raise HTTPException(401, 'Local API token required')

app = FastAPI(title='Local Meeting ASR', lifespan=lifespan, dependencies=[Depends(auth)])

@app.middleware('http')
async def authenticate_all_routes(req, call_next):
    import hmac
    from starlette.responses import JSONResponse
    if not hmac.compare_digest(req.headers.get('authorization',''),'Bearer '+token()):
        return JSONResponse({'detail':'Local API token required'},status_code=401)
    return await call_next(req)

class Request(BaseModel):
    audio_path: str
    num_speakers: int | None = Field(None, ge=1, le=30)
    language: str | None = 'Chinese'
    context: str = Field('', max_length=10000)
    diarize: bool = True
    archive_id: str | None = None

@app.get('/recordings')
def recordings():
    files=[]
    from common import STORAGE
    scan_root=INPUT/'归档' if STORAGE else INPUT
    for p in sorted(scan_root.rglob('*')):
        if len(files)>=200:break
        if allowed_audio(p) and p.is_file() and p.suffix.lower() in {'.wav','.mp3','.m4a','.mp4','.flac','.ogg','.aac','.aiff','.aif','.wma','.mov','.webm'}:
            files.append({'name':str(p.relative_to(INPUT)),'audio_path':str(p),'bytes':p.stat().st_size})
    return {'allowed_input_directory':str(INPUT),'files':files,'limit':200}

@app.get('/health')
def health():
    return {'service':'meeting-asr','version':'1.0','worker_alive':app.state.worker.poll() is None,
            'models': ['Qwen3-ASR-1.7B','Qwen3-ForcedAligner-0.6B'], 'offline': True,
            'allowed_input_directory':str(INPUT),'output_directory':str(OUTPUT),
            'stopping':(RUNTIME/'stopping').exists()}

@app.post('/jobs', status_code=202)
def submit(req: Request):
    with queue_lock():
        if (RUNTIME/'environment-operation.json').exists():raise HTTPException(503,'转写环境正在维护，请完成后再提交录音')
        if (RUNTIME/'stopping').exists():raise HTTPException(503,'Service stopping; retry submission')
        return submit_locked(req)

def submit_locked(req: Request):
    path = Path(req.audio_path).expanduser().resolve()
    if not allowed_audio(path):
        raise HTTPException(403,f'录音只允许从此目录读取：{INPUT}。请先将文件复制到该目录；外部符号链接也不允许。')
    if not path.is_file() or path.suffix.lower() not in {'.wav','.mp3','.m4a','.mp4','.flac','.ogg','.aac','.aiff','.aif','.wma','.mov','.webm'}:
        raise HTTPException(400,'Provide an existing local audio/video file with a supported extension')
    if path.stat().st_size > 20*1024**3:
        raise HTTPException(400,'File exceeds 20 GiB')
    if app.state.worker.poll() is not None:
        raise HTTPException(503,'Worker stopped; restart service')
    job_id=uuid.uuid4().hex
    output_dir=OUTPUT/job_id
    if req.archive_id:
        from archive import get_archive
        try:record=get_archive(req.archive_id)
        except (ValueError,FileNotFoundError):raise HTTPException(400,'Unknown archive')
        if Path(record['audio_path']).resolve()!=path:raise HTTPException(400,'Archive and audio do not match')
        output_dir=Path(record['archive_dir'])/'02_逐字稿'
        if output_dir.exists():output_dir=output_dir/job_id
    job={'id':job_id,'status':'queued','stage':'等待转写','created_at':time.time(),
         'audio_path':str(path),'num_speakers':req.num_speakers,'language':req.language,
         'context':req.context,'diarize':req.diarize,'output_dir':str(output_dir),'archive_id':req.archive_id}
    save(JOBS/(job_id+'.json'),job)
    return job

@app.get('/jobs/{job_id}')
def status(job_id: str):
    try: return read_job(job_id)
    except (FileNotFoundError, ValueError): raise HTTPException(404,'Unknown job')

@app.get('/jobs/{job_id}/result')
def result(job_id: str):
    job=status(job_id)
    if job['status'] != 'completed': raise HTTPException(409,detail=job)
    import json
    return json.loads((Path(job['output_dir'])/'transcript.json').read_text())

app.mount('/',mcp.streamable_http_app())

if __name__=='__main__':
    import uvicorn
    uvicorn.run(app,host='127.0.0.1',port=PORT,log_level='info')
