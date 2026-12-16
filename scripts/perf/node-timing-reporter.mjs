import { realpathSync } from 'node:fs';
import path from 'node:path';

export function normalizeFile(file, root = process.cwd()) {
  const canonical = value => { try { return realpathSync.native(value); } catch { return path.resolve(value); } };
  const absolute = canonical(file), base = canonical(root);
  const relative = path.relative(base, absolute);
  return relative && relative !== '..' && !relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative) ? relative : absolute;
}


// Shared mapping for the standalone reporter and the optional batch sidecar.
export function timingRecord({ type, data }) {
    const kind = type.replace(/^test:/, '');
    if (!['start', 'pass', 'fail', 'skip', 'todo', 'summary'].includes(kind)) return null;
    const result = (kind === 'pass' || kind === 'fail') && data?.todo ? 'todo' : kind === 'pass' && data?.skip ? 'skip' : kind;
    const record = { type: result };
    if (result === 'todo' && kind === 'fail') record.todoFailed = true;
    if (result === 'skip' || result === 'todo') {
      const observed = result === 'skip' ? data?.skip : data?.todo;
      record.reason = typeof observed === 'string' && observed.length ? observed : null;
    }
    if (typeof data?.file === 'string') record.file = normalizeFile(data.file);
    if (typeof data?.name === 'string') record.name = data.name;
    if (Number.isInteger(data?.nesting)) record.nesting = data.nesting;
    if (Number.isFinite(data?.details?.duration_ms)) record.duration_ms = data.details.duration_ms;
    if (['test', 'suite'].includes(data?.details?.type)) record.kind = data.details.type;
    if (kind === 'summary') {
      if (Number.isFinite(data?.duration_ms)) record.duration_ms = data.duration_ms;
      if (typeof data?.success === 'boolean') record.success = data.success;
      if (Number.isInteger(data?.counts?.failed)) record.failed = data.counts.failed;
      if (data?.counts && typeof data.counts === 'object') {
        record.counts = {};
        for (const key of ['tests', 'suites', 'passed', 'failed', 'cancelled', 'skipped', 'todo', 'topLevel']) {
          if (Number.isInteger(data.counts[key]) && data.counts[key] >= 0) record.counts[key] = data.counts[key];
        }
      }
    }
    return record;
}

// Node --test custom reporter. One JSON record per test event; stdout is append-only evidence.
export default async function* nodeTimingReporter(source) {
  for await (const event of source) {
    const record = timingRecord(event);
    if (record) yield `${JSON.stringify(record)}\n`;
  }
}
