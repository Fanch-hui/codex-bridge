const launcherExitStatus = 78;
const diagnosticLineLimit = 128;
const launcherCodes = new Set([
  'operator_stopped',
  'generation_mismatch',
  'lease_unavailable',
  'lease_timeout',
  'lease_lost',
  'output_stalled',
]);

function parseLine(bytes, terminated) {
  const line = bytes.toString('utf8').replace(/\r$/u, '');
  if (line === 'workspace stopped by operator') return 'launcher_operator_stopped';
  if (!terminated) return null;
  const frame = /^CODEX_BRIDGE_CLAUDE_LAUNCHER 1 ([a-z_]+)$/u.exec(line);
  return frame && launcherCodes.has(frame[1]) ? 'launcher_' + frame[1] : null;
}

// Only the last stderr line of the registered launcher is eligible. Node can split a frame
// across chunks; an overlong final line stays ineligible even if its suffix looks like a frame.
export class LauncherDiagnostic {
  constructor(stderr) {
    this.pending = Buffer.alloc(0);
    this.lastCode = null;
    this.ended = new Promise(resolve => {
      stderr.on('data', chunk => this.append(chunk));
      stderr.once('end', () => resolve(this.finalCode));
      stderr.once('error', () => resolve(null));
      stderr.once('close', () => resolve(null));
    });
  }

  append(chunk) {
    const end = chunk.lastIndexOf(10);
    if (end < 0) {
      this.appendPending(chunk);
      return;
    }
    const previous = end === 0 ? -1 : chunk.lastIndexOf(10, end - 1);
    if (previous >= 0) this.pending = Buffer.alloc(0);
    this.appendPending(chunk.subarray(previous + 1, end));
    this.lastCode = this.pending === null ? null : parseLine(this.pending, true);
    this.pending = Buffer.alloc(0);
    this.appendPending(chunk.subarray(end + 1));
  }

  appendPending(chunk) {
    if (this.pending === null) return;
    this.pending = this.pending.length + chunk.length <= diagnosticLineLimit
      ? Buffer.concat([this.pending, chunk]) : null;
  }

  get finalCode() {
    if (this.pending === null) return null;
    return this.pending.length ? parseLine(this.pending, false) : this.lastCode;
  }

  codeForExit(exitCode) {
    return exitCode === launcherExitStatus ? this.ended : null;
  }
}
