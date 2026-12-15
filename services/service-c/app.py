
import os
from flask import Flask, jsonify, send_from_directory

app = Flask(__name__)
NAME = os.environ.get("SERVICE_NAME", "service-a")
HERE = os.path.dirname(os.path.abspath(__file__))

@app.get("/")
@app.get("/health")
def health():
    return jsonify(service=NAME, status="ok")

@app.get("/<path:filename>")
def files(filename):
    return send_from_directory(HERE, filename)
