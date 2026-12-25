"""Retry TCP establishment to the configured API. TLS stays with kubectl/Helm."""

import asyncio
import os
from urllib.parse import urlsplit


async def copy(reader, writer):
    while data := await reader.read(65536):
        writer.write(data)
        await writer.drain()
    writer.write_eof()


async def relay(reader, writer):
    upstream = None
    try:
        for _ in range(6):
            try:
                source, upstream = await asyncio.wait_for(
                    asyncio.open_connection(api.hostname, api.port or 443), 1.5
                )
                break
            except OSError:
                continue
        if upstream is not None:
            await asyncio.gather(copy(reader, upstream), copy(source, writer))
    except OSError:
        pass
    finally:
        writer.close()
        if upstream is not None:
            upstream.close()


async def main():
    async with await asyncio.start_server(relay, "127.0.0.1", 16443) as server:
        await server.serve_forever()


if __name__ == "__main__":
    api = urlsplit(os.environ["KUBE_SERVER"])
    if api.scheme != "https" or not api.hostname:
        raise ValueError("KUBE_SERVER must be an HTTPS URL")
    asyncio.run(main())
