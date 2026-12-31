"""Installation verification only; locally synthesized audio, no user archive writes."""
import argparse,dataclasses,json,sys
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--runtime',required=True);p.add_argument('--sample',required=True);a=p.parse_args()
root=Path(a.runtime);sys.path.insert(0,str(root))
import soundfile as sf
from worker import diarize
from mlx_qwen3_asr import Session,ForcedAligner
audio,sr=sf.read(a.sample,dtype='float32');assert sr==16000 and 0<len(audio)<=sr*15
turns=diarize(audio,1,lambda *_:None);assert turns
session=Session(model=str(root/'models/Qwen3-ASR-1.7B'))
aligner=ForcedAligner(str(root/'models/Qwen3-ForcedAligner-0.6B'))
result=dataclasses.asdict(session.transcribe(audio,language='Chinese',return_timestamps=True,forced_aligner=aligner))
assert result['text'].strip() and result['segments'] and not result.get('truncated')
assert all(0<=x['start']<=x['end']<=len(audio)/sr+.3 for x in result['segments'])
print(json.dumps({'smoke_ok':True,'text':result['text'],'words':len(result['segments']),'speaker_turns':len(turns)},ensure_ascii=False))
