import asyncio
from uuid import uuid4

from common.errors import UpstreamError
from gateway.retry_queue import RecoveryKind, RetryJob, RetryQueue


async def test_deduplicates_pending_and_retries_until_success() -> None:
    calls = 0
    waiting = asyncio.Event()
    release = asyncio.Event()
    done = asyncio.Event()

    async def execute(job: RetryJob) -> None:
        nonlocal calls
        calls += 1
        if calls == 1:
            raise UpstreamError("Loyalty", "down")
        done.set()

    async def sleep(delay: float) -> None:
        assert delay == 10
        waiting.set()
        await release.wait()

    queue = RetryQueue(execute, sleep=sleep)
    job = RetryJob(RecoveryKind.COMPLETE_CANCELLATION, "user", uuid4())
    await queue.enqueue(job)
    await queue.enqueue(job)
    queue.start()
    await asyncio.wait_for(waiting.wait(), 1)
    assert calls == 1
    assert len(queue.pending) == 1
    release.set()
    await asyncio.wait_for(done.wait(), 1)
    await queue.queue.join()
    assert not queue.pending
    await queue.stop()


async def test_delayed_job_retries_with_capped_backoff_without_blocking_ready_jobs() -> None:
    delays: asyncio.Queue[float] = asyncio.Queue()
    release = asyncio.Semaphore(0)
    delayed_done, ready_done = asyncio.Event(), asyncio.Event()
    delayed_job = RetryJob(RecoveryKind.COMPLETE_CANCELLATION, "user", uuid4())
    failures_left = 4

    async def execute(job: RetryJob) -> None:
        nonlocal failures_left
        if job != delayed_job:
            ready_done.set()
        elif failures_left:
            failures_left -= 1
            raise UpstreamError("Loyalty", "down")
        else:
            delayed_done.set()

    async def sleep(delay: float) -> None:
        delays.put_nowait(delay)
        await release.acquire()

    queue = RetryQueue(execute, sleep=sleep)
    await queue.enqueue(delayed_job, delay=True)
    queue.start()
    try:
        assert await asyncio.wait_for(delays.get(), 1) == 10
        assert failures_left == 4
        await queue.enqueue(RetryJob(RecoveryKind.CANCEL_PAYMENT, "user", uuid4()))
        await asyncio.wait_for(ready_done.wait(), 1)

        for expected_delay in (20, 40, 60, 60):
            release.release()
            assert await asyncio.wait_for(delays.get(), 1) == expected_delay
        release.release()
        await asyncio.wait_for(delayed_done.wait(), 1)
        await queue.queue.join()
        assert not queue.pending
    finally:
        await queue.stop()
