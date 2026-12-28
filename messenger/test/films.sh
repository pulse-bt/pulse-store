#!/bin/bash
# Two short films of different shape for the tests
mkdir -p "$1"
ffmpeg -loglevel error -y -f lavfi -i testsrc2=s=1920x1080:r=30:d=3 -f lavfi -i sine=440:d=3 -c:v libx264 -pix_fmt yuv420p -c:a aac "$1/wide.mp4"
ffmpeg -loglevel error -y -f lavfi -i testsrc=s=480x640:r=30:d=3 -f lavfi -i sine=660:d=3 -c:v libx264 -pix_fmt yuv420p -c:a aac "$1/tall.mp4"
