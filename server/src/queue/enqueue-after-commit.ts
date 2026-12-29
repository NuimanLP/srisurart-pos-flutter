import { Logger } from '@nestjs/common';
import type { Queue } from 'bullmq';
import { onTransactionCommit } from '../common/request-context.js';

const logger = new Logger('enqueueAfterCommit');

/**
 * Adds a job once the open transaction has committed, WITHOUT making the answer wait for it.
 *
 * With redis-queue stopped or frozen `Queue.add()` does not settle (BullMQ needs
 * `maxRetriesPerRequest: null`), so an awaited add held back the answer to a bill that was
 * already saved: the counter saw no reply and rang it up as "unclear". The add is not lost by
 * that: ioredis keeps the command and sends it when redis-queue is back, and `jobId` makes a
 * second delivery a no-op. Only a restart of this process during the outage drops it.
 *
 * So use this for work that may be late or, at worst, missing. What must happen with the bill
 * belongs in the bill's transaction.
 */
export function enqueueAfterCommit(queue: Queue, name: string, data: object, jobId: string): void {
  onTransactionCommit(() => {
    queue.add(name, data, { jobId }).catch((err: unknown) => {
      logger.warn(`Job ${jobId} was not queued: ${err}`);
    });
  });
}
