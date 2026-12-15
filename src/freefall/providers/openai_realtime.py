"""Task-scoped WebSocket with isolated planner turns. Audio chunks are raw mono PCM16LE at 24 kHz."""

import asyncio
from contextlib import AsyncExitStack, asynccontextmanager
import base64
import json
import os
import ssl
from dataclasses import asdict
from urllib.parse import urlencode

import certifi
from websockets.asyncio.client import connect

from .base import ProviderError, StreamTiming
from .openai_responses import image_part


class OpenAIRealtime:
    supports_images = True
    supports_audio_in = True

    def __init__(
        self,
        model="gpt-realtime-2.1",
        *,
        api_key=None,
        base_url="https://api.openai.com/v1",
    ):
        self.model = model
        self.name = f"openai-realtime:{model}"
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")

        self._planning = False
        self._socket = None
        self._resources = AsyncExitStack()

    @asynccontextmanager
    async def planning_session(self):
        if self._planning:
            raise ProviderError("Realtime planner is already in use")
        self._planning = True
        try:
            yield
        finally:
            self._planning = False
            self._socket = None
            await self._resources.aclose()

    def _connect(self):
        key = self.api_key or os.environ["OPENAI_API_KEY"]
        url = (
            self.base_url.replace("https://", "wss://", 1)
            + "/realtime?"
            + urlencode({"model": self.model})
        )
        return connect(
            url,
            ssl=ssl.create_default_context(cafile=certifi.where()),
            additional_headers={"Authorization": f"Bearer {key}"},
        )

    @asynccontextmanager
    async def _connection(self, persistent):
        if not persistent:
            async with self._connect() as ws:
                yield ws
            return
        if self._socket is None:
            self._socket = await self._resources.enter_async_context(self._connect())
        try:
            yield self._socket
        except BaseException:
            # A truncated response must never become input to the next turn.
            self._socket = None
            await self._resources.aclose()
            raise

    async def stream(
        self, messages, *, images=(), tools=(), max_tokens=800, audio=None
    ):
        """Supply a finite async iterable of PCM chunks via audio to stream an utterance."""
        self.timing = StreamTiming()
        persistent = self._planning and audio is None
        async with self._connection(persistent) as ws:
            self.timing.mark_headers()

            async def send(kind, **fields):
                await ws.send(json.dumps({"type": kind, **fields}))

            session = {
                "type": "realtime",
                "output_modalities": ["text"],
                "max_output_tokens": max_tokens,
                "audio": {
                    "input": {
                        "turn_detection": None,
                        "format": {"type": "audio/pcm", "rate": 24000},
                    }
                },
            }
            if tools:
                session["tools"] = [{"type": "function", **asdict(t)} for t in tools]
            instructions = [
                m.content for m in messages if m.role in ("system", "developer")
            ]
            if instructions:
                session["instructions"] = "\n".join(instructions)
            await send("session.update", session=session)
            items = []
            for message in messages:
                if message.role in ("system", "developer"):
                    continue
                kind = "output_text" if message.role == "assistant" else "input_text"
                items.append({"type": "message", "role": message.role,
                              "content": [{"type": kind, "text": message.content}]})
            items.extend({"type": "message", "role": "user", "content": [image_part(f)]} for f in images)
            if not persistent:
                for item in items:
                    await send("conversation.item.create", item=item)
            size = 0
            if audio is not None:
                async for chunk in audio:
                    if chunk:
                        size += len(chunk)
                        await send(
                            "input_audio_buffer.append",
                            audio=base64.b64encode(chunk).decode("ascii"),
                        )
            if size:
                await send("input_audio_buffer.commit")
            if persistent:
                await send("response.create", response={"conversation": "none", "input": items})
            else:
                await send("response.create")
            while True:
                event = json.loads(await asyncio.wait_for(ws.recv(), timeout=60))
                if event["type"] == "response.output_text.delta":
                    self.timing.mark_token()
                    yield event["delta"]
                elif event["type"] == "error":
                    raise ProviderError(f"Realtime error: {event['error'].get('code')}")
                elif event["type"] == "response.done":
                    self.timing.mark_done()
                    status = event["response"]["status"]
                    if status != "completed":
                        raise ProviderError(f"Realtime response: {status}")
                    return


def create(model, config):
    return OpenAIRealtime(
        model,
        api_key=config.api_key("openai"),
        base_url=config.base_url("openai") or "https://api.openai.com/v1",
    )
