# Local image for hosts/skaia/tts.nix. Tag it f5-tts:latest.
# Layout matches what tts-setup-voices expects:
#   /workspace/F5-TTS/src/f5_tts/infer/examples/basic/basic_ref_en.wav
#   VOLUME /root/.cache/huggingface/hub
# Pin is F5-TTS v1.2.0 (2026-11-26).

FROM pytorch/pytorch:2.8.0-cuda12.8-cudnn9-devel

USER root

ARG DEBIAN_FRONTEND=noninteractive
ARG F5_TTS_REV=e37d1844d5f9d0aa3e8f83bdea4ca84728afe3ac

RUN set -x \
 && apt-get update \
 && apt-get -y install --no-install-recommends \
      wget curl ca-certificates git \
      build-essential \
      sox libsox-fmt-all libsox-fmt-mp3 libsndfile1-dev ffmpeg \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace

RUN git clone https://github.com/SWivid/F5-TTS.git \
 && cd F5-TTS \
 && git checkout "${F5_TTS_REV}" \
 && git submodule update --init --recursive \
 && pip install -e . --no-cache-dir \
      "torch==2.8.0" \
      "torchaudio==2.8.0" \
      "torchcodec==0.7.0" \
      websockets

ENV SHELL=/bin/bash

VOLUME /root/.cache/huggingface/hub/

EXPOSE 7860

WORKDIR /workspace/F5-TTS
