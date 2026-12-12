"""Process-local recovery queue with capped exponential backoff."""

import asyncio
import logging
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from enum import StrEnum
from uuid import UUID

from common.errors import UpstreamError

logger = logging.getLogger(__name__)

MAX_RETRY_INTERVAL = 60.0


class RecoveryKind(StrEnum):
    CANCEL_PAYMENT = "cancel_payment"
    CANCEL_RESERVATION = "cancel_reservation"
    REVERSE_BOOKING_LOYALTY = "reverse_booking_loyalty"
    COMPLETE_CANCELLATION = "complete_cancellation"
    DECREMENT_LOYALTY = "decrement_loyalty"


@dataclass(frozen=True)
class RetryJob:
    kind: RecoveryKind
    username: str
    operation_uid: UUID
    payment_uid: UUID | None = None
    reservation_uid: UUID | None = None


class RetryQueue:
    def __init__(
        self,
        execute: Callable[[RetryJob], Awaitable[None]],
        *,
        retry_interval: float = 10,
        sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
    ) -> None:
        self.execute = execute
        self.retry_interval = retry_interval
        self._max_retry_interval = max(retry_interval, MAX_RETRY_INTERVAL)
        self.sleep = sleep
        self.queue: asyncio.Queue[tuple[RetryJob, float]] = asyncio.Queue()
        self.pending: set[tuple[RecoveryKind, str, UUID]] = set()
        self._initial_delays: set[tuple[RecoveryKind, str, UUID]] = set()
        self._worker: asyncio.Task[None] | None = None
        self._delayed: set[asyncio.Task[None]] = set()

    async def enqueue(self, job: RetryJob, *, delay: bool = False) -> None:
        key = (job.kind, job.username, job.operation_uid)
        if key not in self.pending:
            self.pending.add(key)
            if delay:
                self._initial_delays.add(key)
            self.queue.put_nowait((job, self.retry_interval))

    def start(self) -> None:
        if self._worker is None:
            self._worker = asyncio.create_task(self._run())

    async def stop(self) -> None:
        tasks = [*self._delayed]
        if self._worker is not None:
            tasks.append(self._worker)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self._worker = None
        self._delayed.clear()

    def _schedule_retry(self, job: RetryJob, delay: float) -> None:
        task = asyncio.create_task(self._later(job, delay))
        self._delayed.add(task)
        task.add_done_callback(self._delayed.discard)

    async def _later(self, job: RetryJob, delay: float) -> None:
        await self.sleep(delay)
        next_delay = min(delay * 2, self._max_retry_interval)
        self.queue.put_nowait((job, next_delay))

    async def _run(self) -> None:
        while True:
            job, next_delay = await self.queue.get()
            key = (job.kind, job.username, job.operation_uid)
            try:
                if key in self._initial_delays:
                    self._initial_delays.remove(key)
                    self._schedule_retry(job, next_delay)
                    continue
                await self.execute(job)
            except UpstreamError as exc:
                if exc.retryable:
                    logger.warning(
                        "Recovery retry in %g s: %s %s (%s)",
                        next_delay,
                        job.kind,
                        job.operation_uid,
                        exc.detail,
                    )
                    self._schedule_retry(job, next_delay)
                else:
                    logger.exception("Permanent recovery failure: %s", job)
                    self.pending.discard(key)
            except Exception:
                logger.exception("Unexpected recovery failure: %s", job)
                self._schedule_retry(job, next_delay)
            else:
                self.pending.discard(key)
            finally:
                self.queue.task_done()
