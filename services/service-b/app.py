"""Demo backend for service-b.

GET / and GET /health return a small JSON status.

Any other path is served as a file from this directory. That is a
deliberate weakness: it simulates a backend that leaks its own .env,
.git or backup files, so we can prove Nginx blocks them before the
request ever reaches the app.
"""
import os

from flask import Flask, jsonify, send_from_directory

app = Flask(__name__)
NAME = os.environ.get("SERVICE_NAME", "service-b")
HERE = os.path.dirname(os.path.abspath(__file__))


@app.get("/")
@app.get("/health")
def health():
    return jsonify(service=NAME, status="ok")


@app.get("/<path:filename>")
def files(filename):
    # send_from_directory refuses paths outside HERE (no ../ traversal),
    # but happily serves dotfiles inside it.
    return send_from_directory(HERE, filename)
