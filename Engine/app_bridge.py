"""Typed JSON interface for the native macOS app; uses the same archives as MCP."""
import asyncio,datetime,json,os,sys,traceback
os.environ['MEETING_NATIVE_BROKER']='1'
from pathlib import Path
from common import ROOT,DATA_ROOT,RUNTIME,JOBS,save,read_job,archive_lock
from archive import INDEX,get_archive,save_minutes

def load_library():
    from organization import visible_tags
    jobs={}
    for p in JOBS.glob('*.json'):
        j=json.loads(p.read_text());aid=j.get('archive_id')
        if aid and j.get('created_at',0)>=jobs.get(aid,{}).get('created_at',0):jobs[aid]=j
    records=[]
    for p in INDEX.glob('*.json'):
        try:
            a=get_archive(p.stem);j=jobs.get(a['archive_id'],{})
            raw=Path(a['audio_path'])
            names=a.get('speaker_names',{})
            records.append({'archive_id':a['archive_id'],'title':a.get('title') or Path(a['original_name']).stem,
                'project':a.get('project_name','未分类'),'category':a.get('category'),'stored_tags':visible_tags(a),'created_at':a['created_at'],'origin':a.get('origin','skill'),
                'status':j.get('status',a.get('status','original_archived')),'stage':j.get('stage','等待转写'),
                'duration':j.get('duration_seconds',0),'job_id':j.get('id'),'archive_dir':a['archive_dir'],
                'audio_path':a['audio_path'],'minutes_path':(a.get('minutes_files') or [None])[-1],
                'summary_source':a.get('summary_source',''),'speakers':j.get('speakers',[]),
                'speaker_names':names,'error':j.get('error'),'bytes':a['bytes'],'archived_at':a.get('archived_at')})
        except (ValueError,FileNotFoundError,KeyError):continue
    return {'records':sorted(records,key=lambda a:a['created_at'],reverse=True),'data_root':str(DATA_ROOT)}

def detail(archive_id):
    a=get_archive(archive_id)
    record=next(x for x in load_library()['records'] if x['archive_id']==archive_id)
    transcript=None
    if record['job_id']:
        j=read_job(record['job_id']);p=Path(j['output_dir'])/'transcript.json'
        if p.exists():transcript=json.loads(p.read_text())
    minutes=Path(record['minutes_path']).read_text() if record['minutes_path'] and Path(record['minutes_path']).exists() else ''
    structured=None
    if a.get('structured_summary_path'):
        p=Path(a['structured_summary_path'])
        if p.exists():structured=json.loads(p.read_text())
    return {'record':record,'transcript':transcript,'minutes_markdown':minutes,'structured':structured,
            'chapters':a.get('chapters',structured.get('chapters',[]) if structured else [])}

def edit_metadata(aid,title=None,speaker_names=None,speaker_key=None,speaker_name=None):
    with archive_lock(aid):
        a=get_archive(aid)
        if title is not None:
            stem=Path(a['original_name']).stem
            name=str(title).strip()[:200] or stem
            # The speaker editor also submits the unchanged title.
            if name!=(a.get('title') or stem):
                a.update(title=name,title_source='manual')
                a.pop('auto_title',None)
        if speaker_names is not None:a['speaker_names']={str(k):str(v).strip()[:80] for k,v in speaker_names.items() if str(v).strip()}
        if speaker_key is not None:
            key=str(speaker_key)
            if not key or len(key)>80:raise ValueError('无效的发言人标识')
            names=dict(a.get('speaker_names',{}))
            name=str(speaker_name or '').strip()[:80]
            if name and name!=key:names[key]=name
            else:names.pop(key,None)
            a['speaker_names']=names
        save(INDEX/(aid+'.json'),a);save(Path(a['archive_dir'])/'归档信息.json',a)
    return detail(aid)

async def dispatch(action,args):
    from organization import backfill_tags, delete_empty_folder, edit_tags, move_records, new_folder, resume_moves
    resume_moves()
    if action=='recover_moves':return {'recovered':True}
    if action=='backfill_tags':return backfill_tags()
    if action=='delete_empty_folder':return delete_empty_folder(**args)
    if action=='new_folder':return new_folder(**args)
    if action=='move_records':return move_records(**args)
    if action=='edit_tags':return edit_tags(**args)
    if action=='library':return load_library()
    if action=='detail':return detail(args['archive_id'])
    if action=='set_archived':
        from record_lifecycle import set_archived
        return set_archived(**args)
    if action=='delete_archived':
        from record_lifecycle import permanently_delete
        return permanently_delete(**args)
    if action=='set_archived_batch':
        from record_lifecycle import set_archived_batch
        return set_archived_batch(**args)
    if action=='delete_archived_batch':
        from record_lifecycle import delete_archived_batch
        return delete_archived_batch(**args)
    if action=='metadata':
        metadata=dict(args)
        metadata['aid']=metadata.pop('archive_id')
        return edit_metadata(**metadata)
    if action in ('preview_segment','save_segment'):
        from worker import segment_action
        return segment_action(action,**args)
    if action=='retry':
        import mcp_server
        d=detail(args['archive_id']);r=d['record']
        if r['status'] in ['running','queued']:raise ValueError('这个录音仍在转写，请勿重复提交')
        previous=read_job(r['job_id']) if r.get('job_id') else {}
        mcp_server.ensure_service()
        job=mcp_server.request('POST','/jobs',json={'audio_path':r['audio_path'],'archive_id':r['archive_id'],
            'num_speakers':previous.get('num_speakers'),'language':previous.get('language','Chinese'),
            'context':previous.get('context',''),'diarize':True})
        return {**job,'archive_dir':r['archive_dir']}
    if action=='lm_models':
        from lm_summary import list_model_catalog
        return list_model_catalog(args.get('settings',{}))
    if action=='lm_start':
        from lm_summary import start_server
        return start_server()
    if action=='summarize':
        from lm_summary import summarize
        return summarize(args['archive_id'],args.get('settings',{}))
    allowed={'meeting_asr_health','list_meeting_recordings','transcribe_meeting_attachment','submit_meeting_transcription','get_transcription_status','get_meeting_transcript','archive_meeting_minutes'}
    if action not in allowed:raise ValueError('Unknown bridge action')
    import mcp_server
    return await getattr(mcp_server,action)(**args)

def main():
    request=json.loads(sys.stdin.read())
    try:result={'result':asyncio.run(dispatch(request['action'],request.get('arguments',{})))}
    except Exception as e:
        traceback.print_exc(file=sys.stderr);result={'error':str(e)}
    print(json.dumps(result,ensure_ascii=False),flush=True)

if __name__=='__main__':main()
