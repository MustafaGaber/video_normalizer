// The entry point of the dedicated worker. One worker serves one request
// (an inspection or a job) and is terminated by the Dart side afterwards.

import { openSource } from './analyze.ts';
import { NormalizerError, toNormalizerError } from './errors.ts';
import { runJob } from './pipeline.ts';
import type { Request, Response } from './protocol.ts';

const scope = self as unknown as {
  postMessage(message: Response): void;
  onmessage: ((event: MessageEvent<Request>) => void) | null;
};

let cancelRequested = false;
let busy = false;

function reply(message: Response): void {
  scope.postMessage(message);
}

function replyError(error: NormalizerError): void {
  reply({ type: 'error', code: error.code, message: error.message, details: JSON.parse(JSON.stringify(error.details)) });
}

scope.onmessage = (event) => {
  const request = event.data;
  if (request.type === 'cancel') {
    cancelRequested = true;
    return;
  }
  if (busy) {
    replyError(new NormalizerError('internal', 'This worker already has a request.'));
    return;
  }
  busy = true;
  void (async () => {
    try {
      if (request.type === 'inspect') {
        const source = await openSource(request.blob);
        source.input.dispose();
        reply({ type: 'inspected', info: source.info });
      } else {
        const result = await runJob(request, {
          isCancelled: () => cancelRequested,
          progress: (stage, fraction) => reply({ type: 'progress', stage, fraction }),
        });
        reply({ type: 'done', ...result });
      }
    } catch (error) {
      replyError(toNormalizerError(error, 'internal', request.type));
    }
  })();
};

reply({ type: 'ready' });
