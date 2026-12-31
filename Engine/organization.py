"""Shared folders and tags for native and skill workflows."""
import datetime
import json
import re
from pathlib import Path

from archive import INDEX, category_folder, destination, get_archive
from common import INPUT, STATE, archive_lock, queue_lock, save
from record_lifecycle import checked_ids, related_jobs, require_idle

COMMON_TAGS = (
    '项目进展', '需求讨论', '方案评审', '工作安排', '客户沟通', '问题排查',
    '技术交流', '培训学习', '复盘总结', '商务洽谈', '家庭生活',
)
TAG_PHRASES = {
    '项目进展': ('进度汇报', '项目进度', '项目进展'),
    '需求讨论': ('需求评审', '需求讨论', '需求确认'),
    '方案评审': ('方案评审', '方案比选'),
    '工作安排': ('工作安排', '工作部署', '任务分工'),
    '客户沟通': ('客户沟通', '客户拜访'),
    '问题排查': ('问题排查', '故障排查'),
    '技术交流': ('技术交流', '技术分享'),
    '培训学习': ('培训学习', '内部培训'),
    '复盘总结': ('项目复盘', '复盘总结'),
    '商务洽谈': ('商务洽谈', '商务谈判'),
    '家庭生活': ('家庭生活',),
}


def clean_tags(values, limit=20):
    if not isinstance(values, list):
        raise ValueError('标签须为列表')
    unique = {}
    for value in values:
        if isinstance(value, str):
            tag = ' '.join(value.strip().lstrip('#').split())[:24]
            if tag:
                unique.setdefault(tag.casefold(), tag)
    return list(unique.values())[:limit]


def tag_catalog():
    tags = list(COMMON_TAGS)
    for path in sorted(INDEX.glob('*.json')):
        try:
            tags.extend(get_archive(path.stem).get('manual_tags', []))
        except (OSError, ValueError, KeyError):
            continue
    return clean_tags(tags, 40)


def suggested_tags(candidates, minutes):
    words = {tag.casefold() for tag in clean_tags(candidates)}
    minutes = minutes.casefold()
    familiar = [
        tag for tag in tag_catalog()
        if tag.casefold() in words or any(phrase.casefold() in minutes
                                         for phrase in TAG_PHRASES.get(tag, ()))
    ][:5]
    topics = [tag for tag in clean_tags(candidates) if 2 <= len(tag) <= 16
              and tag.casefold() in minutes and tag not in {'关键词','会议纪要','未明确'}]
    return clean_tags(familiar + topics, 5)


def visible_tags(record):
    excluded = {tag.casefold() for tag in record.get('excluded_tags', [])}
    automatic = [tag for tag in record.get('auto_tags', []) if tag.casefold() not in excluded]
    return clean_tags(record.get('manual_tags', []) + automatic, None)


def backfill_tags():
    marker = STATE/'tags-v1.json'
    if marker.exists():
        return {'updated':0}
    updated = 0
    for path in INDEX.glob('*.json'):
        with archive_lock(path.stem):
            record = get_archive(path.stem)
            if 'auto_tags' in record or not record.get('structured_summary_path') or not record.get('minutes_files'):
                continue
            folder = Path(record['archive_dir']).resolve()
            summary = Path(record['structured_summary_path']).resolve()
            minutes = Path(record['minutes_files'][-1]).resolve()
            if not all(item.is_relative_to(folder) and item.is_file() for item in (summary,minutes)):
                continue
            candidates = json.loads(summary.read_text()).get('keywords', [])
            record['auto_tags'] = suggested_tags(candidates, minutes.read_text())
            save(folder/'归档信息.json', record)
            save(path, record)
            updated += bool(record['auto_tags'])
    save(marker, {'updated':updated})
    return {'updated':updated}


def edit_tags(archive_id, tags):
    desired = clean_tags(tags)
    retained = {tag.casefold() for tag in desired}
    with archive_lock(archive_id):
        record = get_archive(archive_id)
        auto = {tag.casefold(): tag for tag in record.get('auto_tags', [])}
        manual = {tag.casefold() for tag in record.get('manual_tags', [])}
        excluded = record.get('excluded_tags', []) + list(auto.values())
        record['excluded_tags'] = [tag for tag in clean_tags(excluded, None) if tag.casefold() not in retained]
        record['manual_tags'] = [tag for tag in desired if tag.casefold() not in auto or tag.casefold() in manual]
        save(Path(record['archive_dir'])/'归档信息.json', record)
        save(INDEX/(archive_id+'.json'), record)
    return {'archive_id': archive_id}


def new_folder(name):
    if not name.strip():
        raise ValueError('请输入文件夹名称')
    with queue_lock():
        return {'name': category_folder(name).name}


def delete_empty_folder(name):
    if not isinstance(name, str) or not name or name.startswith('.') or Path(name).name != name:
        raise ValueError('文件夹名称无效')
    if name == '未分类':
        raise ValueError('「未分类」是默认保存位置')
    root = INPUT.resolve()/'归档'/'分类'
    folder = root/name
    with queue_lock():
        if folder.resolve() != folder:
            raise ValueError('文件夹路径无效')
        for index in INDEX.glob('*.json'):
            try:
                record = get_archive(index.stem)
            except FileNotFoundError:
                continue
            category = record.get('category')
            if category is None:
                category = record.get('project_name')
            if (isinstance(category,str) and category.casefold() == name.casefold()
                    or Path(record['archive_dir']).resolve().is_relative_to(folder)):
                raise ValueError('文件夹仍有录音，请先移动其中的录音（包括已归档录音）')
        if not folder.exists():
            return {'name':name}
        if not folder.is_dir():
            raise ValueError('所选项目不是文件夹')

        # Only empty date directories and Finder's own metadata may be removed.
        directories = [folder]
        metadata = []
        for directory in directories:
            for child in directory.iterdir():
                if child.is_symlink():
                    raise ValueError('文件夹内有其他项目，请先在访达中查看')
                if child.name == '.DS_Store' and child.is_file():
                    metadata.append(child)
                elif directory == folder and re.fullmatch(r'\d{4}-\d{2}-\d{2}', child.name) and child.is_dir():
                    directories.append(child)
                else:
                    raise ValueError('文件夹内有其他项目，请先在访达中查看')
        for file in metadata:
            file.unlink(missing_ok=True)
        for directory in reversed(directories):
            directory.rmdir()
    return {'name':name}


def _rebase(path, old, new):
    if isinstance(path, str) and Path(path).is_relative_to(old):
        return str(new/Path(path).relative_to(old))
    return path


def _commit_move(journal, entry):
    old, new = Path(entry['old']), Path(entry['new'])
    root = (INPUT/'归档').resolve()
    if not all(path.is_relative_to(root) and path!=root and path.resolve()==path for path in (old,new)):
        raise ValueError('移动记录中的目录无效')
    if old.exists() and not new.exists():
        old.rename(new)
    if old.exists() or not new.is_dir() or new.resolve()!=new:
        raise RuntimeError('录音移动尚未完成。请确认目标磁盘有空间，并保留移动记录。')
    for path, job in entry['jobs'].items():
        output = Path(job['output_dir'])
        if output.is_relative_to(new):
            transcript = output/'transcript.json'
            if transcript.is_file() and not transcript.is_symlink():
                data = json.loads(transcript.read_text())
                for key in ('source', 'transcript_path'):
                    if key in data:
                        data[key] = _rebase(data[key], old, new)
                save(transcript, data)
            markdown = output/'transcript.md'
            if markdown.is_file() and not markdown.is_symlink():
                lines = markdown.read_text().splitlines(keepends=True)
                if len(lines) > 2 and lines[2].startswith('来源：'):
                    lines[2] = f'来源：{job["audio_path"]}\n'
                    # Same-directory replace preserves the readable previous copy on interruption.
                    import tempfile
                    with tempfile.NamedTemporaryFile(mode='w', dir=output, delete=False) as stream:
                        stream.write(''.join(lines))
                    Path(stream.name).replace(markdown)
        save(Path(path), job)
    record = entry['record']
    save(new/'归档信息.json', record)
    save(INDEX/(record['archive_id']+'.json'), record)
    journal.unlink()


def resume_moves():
    directory = STATE/'folder-moves'
    if not directory.is_dir():
        return
    with queue_lock():
        for journal in directory.glob('*.json'):
            with archive_lock(journal.stem):
                _commit_move(journal, json.loads(journal.read_text()))


def move_records(archive_ids, category=None):
    ids = checked_ids(archive_ids)
    directory = STATE/'folder-moves'
    directory.mkdir(exist_ok=True, mode=0o700)
    moved, failures = [], []
    with queue_lock():
        for aid in ids:
            try:
                with archive_lock(aid):
                    journal = directory/(aid+'.json')
                    if journal.exists():
                        _commit_move(journal, json.loads(journal.read_text()))
                    record = get_archive(aid)
                    jobs = related_jobs(aid)
                    require_idle(jobs)
                    old = Path(record['archive_dir']).resolve()
                    marker = old/'归档信息.json'
                    if old.resolve()!=old or marker.is_symlink() or json.loads(marker.read_text()).get('archive_id')!=aid:
                        raise ValueError('录音目录校验失败')
                    label = category if category is not None else record.get('category', record.get('project_name', ''))
                    origin = record.get('origin', 'skill')
                    if category is None and label=='未分类' and origin!='app':
                        label = ''
                    day = datetime.datetime.fromisoformat(record['created_at']).astimezone(
                        datetime.timezone(datetime.timedelta(hours=8))).date().isoformat()
                    parent = destination(label, origin, day)
                    if parent.resolve()!=parent or not parent.is_relative_to(INPUT.resolve()/'归档'):
                        raise ValueError('目标文件夹无效')
                    new = parent/old.name
                    record['category'] = parent.parent.name if label or origin=='app' else ''
                    if new == old:
                        save(marker, record)
                        save(INDEX/(aid+'.json'), record)
                    else:
                        parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                        if new.exists() or new.is_symlink():
                            raise ValueError('目标已存在同一录音目录')
                        record['archive_dir'] = str(new)
                        for key in ('audio_path', 'structured_summary_path', 'transcript_path'):
                            if key in record:
                                record[key] = _rebase(record[key], old, new)
                        record['minutes_files'] = [_rebase(path, old, new) for path in record.get('minutes_files', [])]
                        relocated = {}
                        for _, job in jobs:
                            output = Path(job['output_dir'])
                            if output.is_relative_to(old):
                                transcript = output/'transcript.json'
                                if output.resolve()!=output or transcript.is_symlink():
                                    raise ValueError('逐字稿路径无效')
                                if transcript.is_file():
                                    json.loads(transcript.read_text())
                        for path, job in jobs:
                            for key in ('audio_path', 'output_dir'):
                                if key in job:
                                    job[key] = _rebase(job[key], old, new)
                            if 'files' in job:
                                job['files'] = {key: _rebase(file, old, new) for key,file in job['files'].items()}
                            relocated[str(path)] = job
                        entry = {'old':str(old), 'new':str(new), 'record':record, 'jobs':relocated}
                        save(journal, entry)
                        _commit_move(journal, entry)
                    moved.append(aid)
            except (OSError, ValueError, KeyError, RuntimeError) as exc:
                failures.append({'archive_id':aid, 'error':str(exc)})
    return {'moved_ids':moved, 'failed':failures}
