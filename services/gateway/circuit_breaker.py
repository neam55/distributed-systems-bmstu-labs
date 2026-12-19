"""Concurrency-safe, process-local circuit breaker for upstream reads."""

import asyncio
import logging
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass

import httpx

from common.errors import UpstreamError

logger = logging.getLogger(__name__)


@dataclass(frozen=True, slots=True)
class _CallResult:
    failed: bool
    slow: bool


class SlidingWindow:
    """Keep the last N completed calls in a circular buffer."""

    def __init__(self, size: int) -> None:
        if size <= 0:
            raise ValueError("Window size must be positive")
        self.size = size
        self.clear()

    def clear(self) -> None:
        self._calls: list[_CallResult | None] = [None] * self.size
        self._next = 0
        self.total = self.failures = self.slow = 0

    def record(self, *, failed: bool, slow: bool) -> None:
        oldest = self._calls[self._next]
        if oldest is None:
            self.total += 1
        else:
            self.failures -= oldest.failed
            self.slow -= oldest.slow

        self._calls[self._next] = _CallResult(failed, slow)
        self.failures += failed
        self.slow += slow
        self._next = (self._next + 1) % self.size


class CircuitBreaker:
    def __init__(
        self,
        service: str,
        *,
        window_size: int = 10,
        minimum_calls: int = 3,
        failure_rate: float = 50,
        slow_call_duration: float = 1.0,
        slow_call_rate: float = 100,
        recovery_timeout: float = 5.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        if minimum_calls <= 0 or recovery_timeout <= 0 or slow_call_duration <= 0:
            raise ValueError("Circuit breaker settings must be positive")
        if not (0 < failure_rate <= 100 and 0 < slow_call_rate <= 100):
            raise ValueError("Rate thresholds must be in (0, 100]")
        if minimum_calls > window_size:
            raise ValueError("minimum_calls cannot exceed window_size")
        self.service = service
        self.window = SlidingWindow(window_size)
        self.minimum_calls = minimum_calls
        self.failure_rate = failure_rate
        self.slow_call_duration = slow_call_duration
        self.slow_call_rate = slow_call_rate
        self.recovery_timeout = recovery_timeout
        self.clock = clock
        self.state = "CLOSED"
        self._opened_at = 0.0
        self._generation = 0
        self._lock = asyncio.Lock()

    def _transition(self, state: str) -> None:
        logger.info("Circuit breaker %s: %s -> %s", self.service, self.state, state)
        self.state = state
        self._generation += 1
        if state == "CLOSED":
            self.window.clear()

    def _record(self, started: float, *, failed: bool) -> None:
        now = self.clock()
        slow = now - started >= self.slow_call_duration
        if self.state == "HALF_OPEN":
            if not failed and not slow:
                self._transition("CLOSED")
                return
        else:
            window = self.window
            window.record(failed=failed, slow=slow)
            if window.total < self.minimum_calls:
                return
            if (
                window.failures * 100 < self.failure_rate * window.total
                and window.slow * 100 < self.slow_call_rate * window.total
            ):
                return
        self._opened_at = now
        self._transition("OPEN")

    async def call(self, request: Callable[[], Awaitable[httpx.Response]]) -> httpx.Response:
        async with self._lock:
            if self.state == "OPEN" and self.clock() - self._opened_at >= self.recovery_timeout:
                self._transition("HALF_OPEN")
            elif self.state != "CLOSED":
                raise UpstreamError(self.service, "Circuit is open")
            generation = self._generation
            started = self.clock()
        try:
            response = await request()
        except BaseException as exc:
            async with self._lock:
                if generation == self._generation:
                    if isinstance(exc, UpstreamError) and exc.retryable:
                        self._record(started, failed=True)
                    elif self.state == "HALF_OPEN":
                        if isinstance(exc, asyncio.CancelledError):
                            self._opened_at = self.clock()
                            self._transition("OPEN")
                        else:
                            self._transition("CLOSED")
            raise
        async with self._lock:
            if generation == self._generation:
                self._record(started, failed=False)
        return response
