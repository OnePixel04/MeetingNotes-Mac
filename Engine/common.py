import json, os, secrets, tempfile
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parent
STORAGE = json.loads((ROOT/'storage.json').read_text()) if (ROOT/'storage.json').exists() else {}
DATA_ROOT = Path(STORAGE.get('data_root',str(ROOT))).expanduser()
RUNTIME = ROOT / '.runtime'
STATE = Path(STORAGE.get('state_root',str(ROOT)))
JOBS = STATE / 'jobs'
OUTPUT = ROOT / 'output'
INPUT = DATA_ROOT if STORAGE else ROOT / '待转写录音'
PORT = 18766
URL = f'http://127.0.0.1:{PORT}'
for p in [RUNTIME, JOBS, OUTPUT]+([INPUT] if not STORAGE or os.environ.get('MEETING_NATIVE_BROKER')=='1' else []):
    p.mkdir(parents=True,exist_ok=True, mode=0o700)
os.environ['HF_HOME'] = str(ROOT / '.cache/huggingface')
os.environ['HF_HUB_OFFLINE'] = '1'
os.environ['HF_HUB_DISABLE_TELEMETRY'] = '1'
os.environ['TOKENIZERS_PARALLELISM'] = 'false'

def token():
    path = RUNTIME / 'api-token'
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        return path.read_text().strip()
    value = secrets.token_urlsafe(32)
    with os.fdopen(fd, 'w') as f: f.write(value)
    return value

def save(path, data):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix='.', suffix='.tmp')
    with os.fdopen(fd, 'w') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(temp, path)

def read_job(job_id):
    if len(job_id) != 32 or any(c not in '0123456789abcdef' for c in job_id):
        raise ValueError('Invalid job ID')
    return json.loads((JOBS / (job_id + '.json')).read_text())

def allowed_audio(path):
    """Resolve symlinks before checking; a same-prefix sibling is not a child."""
    resolved = Path(path).expanduser().resolve()
    approved=(INPUT/'归档') if STORAGE else INPUT
    return resolved.is_relative_to(approved.resolve())

@contextmanager
def queue_lock():
    import fcntl
    with open(RUNTIME/'queue.lock','w') as f:
        fcntl.flock(f,fcntl.LOCK_EX)
        yield

@contextmanager
def archive_lock(archive_id):
    """Serialize App/Skill revisions and metadata edits for the same recording."""
    import fcntl
    if len(archive_id)!=32 or any(c not in '0123456789abcdef' for c in archive_id):
        raise ValueError('Invalid archive ID')
    locks=RUNTIME/'archive-locks';locks.mkdir(mode=0o700,exist_ok=True)
    with (locks/(archive_id+'.lock')).open('a') as f:
        fcntl.flock(f,fcntl.LOCK_EX)
        yield

def stamp(seconds):
    ms = round(float(seconds)*1000)
    return f'{ms//3600000:02}:{ms//60000%60:02}:{ms//1000%60:02}.{ms%1000:03}'
