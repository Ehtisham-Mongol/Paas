// Connects two emulators running device_check.dart, in place of Bluetooth.
const waiting = [];
require('net').createServer((s) => {
  s.on('error', () => {});
  s.on('close', () => { const i = waiting.indexOf(s); if (i >= 0) waiting.splice(i, 1); });
  waiting.push(s);
  if (waiting.length < 2) return;
  const [host, joiner] = waiting.splice(0);
  host.write(Buffer.from([0]));
  joiner.write(Buffer.from([1]));
  setTimeout(() => { host.pipe(joiner); joiner.pipe(host); }, 500);
}).listen(5599, '127.0.0.1');
