import { realpathSync } from 'node:fs';
import path from 'node:path';

export function normalizeFile(file, root = process.cwd()) {
  const canonical = value => { try { return realpathSync.native(value); } catch { return path.resolve(value); } };
  const absolute = canonical(file), base = canonical(root);
  const relative = path.relative(base, absolute);
  return relative && relative !== '..' && !relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative) ? relative : absolute;
}


// Node --test custom reporter. One JSON record per test event; stdout is append-only evidence.
export default async function* nodeTimingReporter(source) {
  for await (const { type, data } of source) {
    const kind = type.replace(/^test:/, '');
    if (!['start', 'pass', 'fail', 'skip', 'todo', 'summary'].includes(kind)) continue;
    const result = (kind === 'pass' || kind === 'fail') && data?.todo ? 'todo' : kind === 'pass' && data?.skip ? 'skip' : kind;
    const record = { type: result };
    if (result === 'todo' && kind === 'fail') record.todoFailed = true;
    if (typeof data?.file === 'string') record.file = normalizeFile(data.file);
    if (typeof data?.name === 'string') record.name = data.name;
    if (Number.isInteger(data?.nesting)) record.nesting = data.nesting;
    if (Number.isFinite(data?.details?.duration_ms)) record.duration_ms = data.details.duration_ms;
    if (kind === 'summary') {
      if (Number.isFinite(data?.duration_ms)) record.duration_ms = data.duration_ms;
      if (typeof data?.success === 'boolean') record.success = data.success;
      if (Number.isInteger(data?.counts?.failed)) record.failed = data.counts.failed;
    }
    yield `${JSON.stringify(record)}\n`;
  }
}
