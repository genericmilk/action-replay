"""Run with python3 Tests/live_mcp.py after a build. Requires ffmpeg."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
os.chdir(root)
helper = sys.argv[1] if len(sys.argv) > 1 else "build/Action Replay.app/Contents/MacOS/action-replay-mcp"

with tempfile.TemporaryDirectory() as tmp:
    video = Path(tmp).resolve() / "Example.mov"
    editor = Path(tmp) / "editor"
    env = dict(os.environ, CFFIXED_USER_HOME=tmp)
    subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i",
                    "testsrc2=s=320x200:r=30:d=2,drawbox=x=0:y=0:w=24:h=ih:c=magenta:t=fill,"
                    "drawbox=x=iw-24:y=0:w=24:h=ih:c=yellow:t=fill", "-c:v", "h264", str(video)], check=True)
    subprocess.run(["swiftc", "-whole-module-optimization", "-o", editor, "Tests/LiveEditor.swift", *Path("ActionReplay/Model").glob("*.swift"),
                    *Path("ActionReplay/Support").glob("*.swift"), "ActionReplay/Views/AnnotationRenderer.swift"], check=True)

    def launch(*args):
        return subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)

    def send(proc, line):
        print(line, file=proc.stdin, flush=True)
        response = proc.stdout.readline()
        assert response, f"Process stopped during {line}"
        return response.strip()

    def call(name, *, expect_error=False, **arguments):
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
        result = json.loads(send(mcp, json.dumps(request)))["result"]
        assert bool(result.get("isError")) == expect_error, result
        return result["content"]

    def read(name="get_annotations", **arguments):
        return json.loads(call(name, **arguments)[0]["text"])

    with launch(helper) as mcp:
        assert "No matching" in call("list_sessions")[0]["text"]
        with launch(editor, video) as app:
            def edit(command):
                assert send(app, command) == "ok"

            edit("open")
            edit("keyboard")
            edit("layout")
            edit("switch")
            assert read()["frames"] == []
            edit("annotate")
            row, = read("list_sessions")
            assert row["isOpen"] and row["hasUnsavedChanges"] and row["annotatedFrames"] == [0]
            assert read()["frames"][0]["annotations"][0]["note"] == "Look here"
            assert not video.with_suffix(".actionreplay").exists()
            edit("save")
            assert not read("list_sessions")[0]["hasUnsavedChanges"]
            edit("change")
            link = video.with_name("Alias.mov")
            link.symlink_to(video)
            for args in [{}, {"video": "example"}, {"video": video.name}, {"video": str(video)}, {"video": str(link)}]:
                frame, = read(**args)["frames"]
                assert frame["comment"] == "New comment" and frame["annotations"][1]["text"] == "Still typing"
            row, = read("list_sessions")
            assert row["annotationCount"] == 2 and row["hasUnsavedChanges"]
            caption, image = call("get_frame_image", frame=0)
            assert "New comment" in caption["text"] and image["type"] == "image"
            assert image["data"] != call("get_frame_image", frame=0, annotated=False)[1]["data"]
            assert call("get_annotations", include_images=True)[2]["type"] == "image"
            edit("clear")
            assert read()["frames"] == [] and read(video=str(video))["frames"] == []
            assert "No matching" in call("list_sessions")[0]["text"]
            assert read("list_sessions", include_empty=True)[0]["annotationCount"] == 0
            edit("close")
            assert read()["frames"][0]["comment"] == "First comment"
            edit("open")
            assert read()["frames"] == []
            edit("annotate")
            assert read("get_frameset", frame=0)["imageFrames"] == [0]
            edit("context")
            assert read()["frames"][0]["context"] == dict(beforeFrames=0, afterFrames=4, startFrame=0, endFrame=4)
            content = call("get_frameset", frame=0)
            short = json.loads(content[0]["text"])
            assert short["imageFrames"] == list(range(5)) and not short["sampled"]
            assert short["notes"][0]["annotations"][0]["note"] == "Look here"
            assert short["notes"][1]["comment"] == "It starts moving"
            assert [item["type"] for item in content[1:]] == ["text", "image"] * 5
            raw = call("get_frameset", frame=0, annotated=False)
            assert raw[2] != content[2] and raw[4:] == content[4:]
            for index, image in enumerate(raw[2::2]):
                assert image == call("get_frame_image", frame=index, annotated=False)[1]
            preview = read("get_frameset", frame=3)
            assert preview["anchorFrame"] == 3 and preview["sampled"]
            indices = preview["imageFrames"]
            assert len(indices) == 8 and indices == sorted(set(indices)) and {0, 3, 17} <= set(indices)
            start = preview["startFrame"]
            pages = []
            while start is not None:
                page = read("get_frameset", frame=3, start_frame=start)
                assert not page["sampled"] and page["notes"] == preview["notes"]
                pages.extend(page["imageFrames"])
                start = page.get("nextStartFrame")
                assert start is None or start == len(pages)
            assert pages == list(range(18))
            call("get_frameset", frame=3, start_frame=18, expect_error=True)
            call("get_frameset", frame=1, expect_error=True)
            edit("save")
            assert read("get_frameset", frame=3)["imageFrames"] == indices
            edit("change")
        assert read()["frames"][0]["comment"] == "First comment"
        assert read("get_frameset", frame=3)["imageFrames"] == indices
        assert not read("list_sessions")[0]["isOpen"]
    print("Live MCP, frame context, playback, video layout and project switching checks passed.")
