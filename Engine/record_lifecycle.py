"""Two-step record management. Destructive actions are native-App-only."""
import datetime,json,shutil
from contextlib import ExitStack
from pathlib import Path
from common import INPUT,JOBS,save,queue_lock,archive_lock
from archive import INDEX,get_archive

def related_jobs(archive_id):
    jobs=[]
    for path in JOBS.glob('*.json'):
        job=json.loads(path.read_text())
        if job.get('archive_id')==archive_id:jobs.append((path,job))
    return jobs

def require_idle(jobs):
    if any(job.get('status') in ['queued','running'] for _,job in jobs):
        raise ValueError('这条录音仍在转写，请完成后再归档或删除')

def set_archived(archive_id,archived):
    if not isinstance(archived,bool):raise ValueError('归档状态必须为布尔值')
    with queue_lock(),archive_lock(archive_id):
        record=get_archive(archive_id)
        require_idle(related_jobs(archive_id))
        if archived:
            record.setdefault('archived_at',datetime.datetime.now(datetime.timezone.utc).isoformat())
        else:record.pop('archived_at',None)
        save(INDEX/(archive_id+'.json'),record)
        save(Path(record['archive_dir'])/'归档信息.json',record)
    return {'archive_id':archive_id,'archived':archived}

def checked_ids(archive_ids):
    if not isinstance(archive_ids,list) or not archive_ids or any(not isinstance(x,str) or len(x)!=32 or any(c not in '0123456789abcdef' for c in x) for x in archive_ids):
        raise ValueError('请选择有效的录音记录')
    return list(dict.fromkeys(archive_ids))

def set_archived_batch(archive_ids,archived):
    ids=checked_ids(archive_ids)
    if not isinstance(archived,bool):raise ValueError('归档状态必须为布尔值')
    with ExitStack() as locks:
        locks.enter_context(queue_lock())
        for aid in sorted(ids):locks.enter_context(archive_lock(aid))
        records=[get_archive(aid) for aid in ids]
        for aid in ids:require_idle(related_jobs(aid))
        # Validate the entire selection before changing any record.
        snapshots=[]
        for record in records:
            for path in [INDEX/(record['archive_id']+'.json'),Path(record['archive_dir'])/'归档信息.json']:
                snapshots.append((path,json.loads(path.read_text())))
        try:
            for record in records:
                if archived:record.setdefault('archived_at',datetime.datetime.now(datetime.timezone.utc).isoformat())
                else:record.pop('archived_at',None)
                save(INDEX/(record['archive_id']+'.json'),record)
                save(Path(record['archive_dir'])/'归档信息.json',record)
        except OSError:
            for path,original in snapshots:save(path,original)
            raise
    return {'archive_ids':ids,'archived':archived}

def validate_deletion(archive_id):
    record=get_archive(archive_id)
    if not record.get('archived_at'):raise ValueError('请先将录音移入已归档，再彻底删除')
    jobs=related_jobs(archive_id);require_idle(jobs)
    supplied=Path(record['archive_dir']);folder=supplied.resolve()
    approved=(INPUT/'归档').resolve()
    if supplied.is_symlink() or folder==approved or not folder.is_relative_to(approved):
        raise ValueError('录音目录不在允许删除的范围内')
    marker=folder/'归档信息.json'
    if marker.is_symlink() or not marker.is_file() or json.loads(marker.read_text()).get('archive_id')!=archive_id:
        raise ValueError('录音目录的归属信息不一致，已停止删除')
    paths=[record['audio_path']]+record.get('minutes_files',[])
    paths += [job['output_dir'] for _,job in jobs if job.get('output_dir')]
    if any(not Path(path).resolve().is_relative_to(folder) for path in paths):
        raise ValueError('这条记录包含目录外的文件，请先核对归档目录')
    return folder,jobs

def delete_files(archive_id,folder,jobs):
    shutil.rmtree(folder)
    for path,_ in jobs:path.unlink(missing_ok=True)
    (INDEX/(archive_id+'.json')).unlink()

def permanently_delete(archive_id,confirm_archive_id):
    if confirm_archive_id!=archive_id:raise ValueError('请明确确认要彻底删除的这条录音')
    with queue_lock(),archive_lock(archive_id):
        folder,jobs=validate_deletion(archive_id)
        delete_files(archive_id,folder,jobs)
    return {'archive_id':archive_id,'deleted':True}

def delete_archived_batch(archive_ids,confirm_archive_ids):
    ids=checked_ids(archive_ids)
    if set(checked_ids(confirm_archive_ids))!=set(ids):raise ValueError('请确认本次所选的全部录音')
    deleted=[];failed=[]
    with ExitStack() as locks:
        locks.enter_context(queue_lock())
        for aid in sorted(ids):locks.enter_context(archive_lock(aid))
        plans=[(aid,*validate_deletion(aid)) for aid in ids]
        for i,(_,folder,_) in enumerate(plans):
            if any(folder.is_relative_to(other) or other.is_relative_to(folder) for _,other,_ in plans[i+1:]):
                raise ValueError('所选录音的目录存在重叠，已停止删除')
        for aid,folder,jobs in plans:
            try:delete_files(aid,folder,jobs);deleted.append(aid)
            except OSError as exc:failed.append({'archive_id':aid,'error':str(exc)})
    return {'deleted_ids':deleted,'failed':failed}
