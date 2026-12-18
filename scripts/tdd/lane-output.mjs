// #1140 fix1: the App lane's own writers for fd 1 and fd 2. In CI both fds are one pipe (`{ … } 2>&1 | tee`). Node's
// process.stdout and process.stderr write to a pipe asynchronously on macOS: a large relayed stderr chunk is queued
// once the pipe is full, and a later small stdout write (the lane's filter or count line) can reach the pipe before
// that queued tail, landing inside a test line (hosted run 50346652523-1, App group 2). Every write here completes
// before it returns, so the pipe receives the lane's output in program order whichever fd it uses.
import { writeSync } from 'node:fs';

const pause = new Int32Array(new SharedArrayBuffer(4));

/** A writer that hands `text` to `fd` completely before returning; it waits out EAGAIN on a non-blocking pipe. */
export function orderedWriter(fd) {
  return text => {
    let buffer = Buffer.from(String(text));
    while (buffer.length) {
      try { buffer = buffer.subarray(writeSync(fd, buffer)); }
      catch (error) {
        if (error.code !== 'EAGAIN') throw error;
        Atomics.wait(pause, 0, 0, 2);
      }
    }
    return true;
  };
}
export const laneStdout = orderedWriter(1);
export const laneStderr = orderedWriter(2);
