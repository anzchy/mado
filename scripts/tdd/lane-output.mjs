// #1140 fix1: the App lane's own writers for fd 1 and fd 2. Stub: today's process streams (Stub-For 1140-FIX1-WI-1).
export function orderedWriter(fd) {
  const stream = fd === 2 ? process.stderr : process.stdout;
  return text => stream.write(text);
}
export const laneStdout = orderedWriter(1);
export const laneStderr = orderedWriter(2);
