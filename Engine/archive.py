"""Archive only the explicitly supplied recording; never scan source directories."""
import datetime, hashlib, json, os, re, shutil, uuid
from pathlib import Path
from common import ROOT, INPUT, RUNTIME, STATE, save, read_job, archive_lock, queue_lock

AUDIO_EXTENSIONS={'.wav','.mp3','.m4a','.mp4','.flac','.ogg','.aac','.aiff','.aif','.wma','.mov','.webm'}
INDEX=(STATE/'archive-index') if STATE!=ROOT else RUNTIME/'archive-index'
INDEX.mkdir(mode=0o700,exist_ok=True)

def get_archive(archive_id):
    if len(archive_id)!=32 or any(c not in '0123456789abcdef' for c in archive_id):raise ValueError('Invalid archive ID')
    record=json.loads((INDEX/(archive_id+'.json')).read_text())
    folder=Path(record['archive_dir']).resolve()
    if not folder.is_relative_to((INPUT/'归档').resolve()):raise ValueError('Archive path outside approved root')
    return record

SOURCE_FOLDERS={'app':'会议记录 App','codex':'Codex','qoder':'Qoder','skill':'其他技能'}

def safe_component(value,fallback='未分类'):
    return re.sub(r'[\x00-\x1f/\\:*?"<>|]+','-',value).strip(' .')[:60].rstrip(' .') or fallback

def category_folder(name):
    name=safe_component(name)
    root=INPUT.resolve()/'归档'/'分类'
    directory=root/name
    if directory.resolve()!=directory or not directory.is_relative_to((INPUT/'归档').resolve()):
        raise ValueError('分类路径必须位于资料库内')
    directory.mkdir(parents=True,exist_ok=True,mode=0o700)
    # Use the stored spelling on case-insensitive volumes.
    return next((child for child in root.iterdir() if child.name.casefold()==name.casefold() and child.is_dir() and not child.is_symlink()),directory)

def destination(name,origin,day):
    if name or origin=='app':
        return category_folder(name or '未分类')/day
    return INPUT.resolve()/'归档'/'来源'/SOURCE_FOLDERS.get(origin,'其他技能')/day

def import_recording(source_path,project_name='未分类',origin='skill',category=None):
    supplied=Path(source_path).expanduser()
    if not supplied.is_absolute():raise ValueError('请使用附件提供的绝对路径，不要猜测文件位置')
    source=supplied.resolve(strict=True)
    if not source.is_file() or supplied.suffix.lower() not in AUDIO_EXTENSIONS:raise ValueError('不是支持的录音或视频文件')
    if not 0<source.stat().st_size<=20*1024**3:raise ValueError('录音必须大于0字节且不超过20GiB')
    archive_id=uuid.uuid4().hex
    day=datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=8))).strftime('%Y-%m-%d')
    selected=category.strip() if category is not None else project_name.strip()
    if category is None and selected=='未分类' and origin!='app':selected=''
    # Reserve the destination before releasing the lock shared with folder deletion.
    with queue_lock():
        parent=destination(selected,origin,day)
        if parent.resolve()!=parent:raise ValueError('归档目录不能通过符号链接跳转')
        folder=parent/(safe_component(supplied.stem)+'-'+archive_id[:8])
        original=folder/'01_原始录音'/supplied.name
        original.parent.mkdir(parents=True,mode=0o700)
    try:
        with source.open('rb') as src,original.open('xb') as dest:shutil.copyfileobj(src,dest,1024**2)
        if source.stat().st_size!=original.stat().st_size:raise RuntimeError('源文件在复制时改变或复制不完整')
        with original.open('rb') as f:original_hash=hashlib.file_digest(f,'sha256').hexdigest()
        with source.open('rb') as f:source_hash=hashlib.file_digest(f,'sha256').hexdigest()
        if original_hash!=source_hash:raise RuntimeError('归档校验失败；原始文件可能仍在录制或同步')
        record={'archive_id':archive_id,'archive_dir':str(folder),'original_name':supplied.name,
            'source_path':str(supplied),'audio_path':str(original),'sha256':original_hash,
            'bytes':original.stat().st_size,'project_name':project_name,'category':parent.parent.name if selected or origin=='app' else '',
            'origin':origin,'created_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),
            'status':'original_archived','minutes_files':[]}
        save(INDEX/(archive_id+'.json'),record);save(folder/'归档信息.json',record)
        return record
    except Exception:
        # Keep partial archives for diagnosis; never remove/modify the source.
        raise

def apply_summary_title(record,structured,markdown,source):
    # Called under archive_lock using the latest metadata. Legacy explicit
    # titles were set by the editor, even if equal to the original filename.
    current=record.get('title')
    origin=record.get('title_source')
    if origin not in (None,'ai') or (current and (origin!='ai' or current!=record.get('auto_title'))):
        return
    if source=='app-edited':return
    if structured:
        raw=structured.get('title')
    elif source in ('codex','qoder','assistant'):
        heading=re.match(r'^#\s+(.+)$',markdown.strip().split('\n',1)[0])
        raw=heading[1] if heading else None
    else:return
    if not isinstance(raw,str) or '\n' in raw or '\r' in raw:return
    title=re.sub(r'[\x00-\x1f/\\:*?"<>|]+',' ',raw)
    title=' '.join(title.split()).strip(' #*。.「」“”《》')
    title=re.sub(r'^(?:AI\s*)?(?:会议纪要|录音总结|标题|纪要标题)[： ]+','',title,flags=re.I)
    if not 2<=len(title)<=48 or not any(c.isalpha() for c in title):return
    if re.fullmatch(r'(?:AI\s*)?(?:会议纪要|会议记录|会议总结|录音总结|录音纪要|录音|未命名|未明确|未知|标题|总结|摘要|纪要|视频总结|日常生活|工作会议|咨询记录|个人日记|学习笔记|访谈播客|灵感随记|null|none|untitled)(?:\s*\d+)?',title,re.I):return
    if re.search(r'时间待核对|[\[【]\d+(?:\.\d+)?s[\]】]',title):return
    record.update(title=title,title_source='ai',auto_title=title)

def save_minutes(job_id,markdown,source='assistant',structured=None,chapters=None,tags=None):
    job=read_job(job_id)
    if not job.get('archive_id'):raise ValueError('此旧任务没有原音归档；请使用新版附件转写流程')
    with archive_lock(job['archive_id']):
        return _save_minutes(job_id,markdown,source,structured,chapters,tags)

def _save_minutes(job_id,markdown,source='assistant',structured=None,chapters=None,tags=None):
    job=read_job(job_id)
    if job['status']!='completed':raise ValueError('转写尚未成功，不能标记为已归档会议纪要')
    if not job.get('archive_id'):raise ValueError('此旧任务没有原音归档；请使用新版附件转写流程')
    if not markdown.strip():raise ValueError('会议纪要不能为空')
    record=get_archive(job['archive_id']);folder=Path(record['archive_dir'])
    dest=folder/'03_会议纪要';dest.mkdir(mode=0o700,exist_ok=True)
    for revision in range(1,10000):
        path=dest/f'会议纪要-r{revision:02}.md'
        try:
            with path.open('x') as f:f.write(markdown.rstrip()+'\n')
            break
        except FileExistsError:continue
    else:raise RuntimeError('纪要版本过多')
    record['minutes_files'].append(str(path));record['status']='minutes_archived';record['job_id']=job_id
    record['summary_source']=source
    apply_summary_title(record,structured,markdown,source)
    from organization import suggested_tags
    if structured is not None or tags is not None or source in {'codex','qoder','assistant'}:
        candidates=tags if tags is not None else structured.get('keywords',[]) if structured else []
        record['auto_tags']=suggested_tags(candidates,markdown)
    if structured is not None:
        structure_path=path.with_suffix('.json');save(structure_path,structured)
        record['structured_summary_path']=str(structure_path)
    else:record.pop('structured_summary_path',None)
    chapter_source=chapters if chapters is not None else structured.get('chapters',[]) if structured else None
    if chapter_source is not None:
        cleaned=[]
        for chapter in chapter_source:
            if not isinstance(chapter,dict):continue
            try:start=float(chapter.get('start',0))
            except (ValueError,TypeError):continue
            if 0<=start<=job.get('duration_seconds',0):
                cleaned.append({'start':start,'title':str(chapter.get('title','章节'))[:160],'summary':str(chapter.get('summary',''))})
        record['chapters']=sorted(cleaned,key=lambda x:x['start'])
    save(INDEX/(record['archive_id']+'.json'),record);save(folder/'归档信息.json',record)
    (folder/'归档索引.md').write_text('\n'.join([
        '# 会议归档','',f'项目：{record["project_name"]}',f'原始录音：{record["original_name"]}',
        f'录音 SHA256：`{record["sha256"]}`','',
        '- 原始录音：01_原始录音/（保留原文件名）','- 逐字稿、时间戳、字幕：02_逐字稿/',
        '- 会议纪要及修订版本：03_会议纪要/','',
        '录音归档副本经大小与 SHA256 校验。转写和纪要仍需人工核对。'])+'\n')
    return {'job_id':job_id,'archive_dir':str(folder),'minutes_path':str(path),'original_audio':record['audio_path'],
            'transcript_path':job['files']['md'],'status':'minutes_archived'}
