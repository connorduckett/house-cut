#!/bin/bash
# Makes the short test clips the checks use, in build/media. Needs ffmpeg. Skips what's already there.
set -euo pipefail; cd "$(dirname "$0")/.."; M=build/media; mkdir -p $M; F="ffmpeg -y -nostdin -loglevel error"
[ -f $M/done ] && [ -f $M/pauses.wav ] && [ -f $M/ticks.wav ] && exit 0
say -o $M/talk.aiff "Good morning church. Welcome to the house. Today we are going to talk about grace. Um, grace is not something that you earn. It is a gift. Let me say that again. Grace is a gift, and it changes everything about how we live. Now turn with me to the book of Ephesians, chapter two."
$F -i $M/talk.aiff -ar 48000 -ac 2 $M/talk.wav &
$F -i $M/talk.aiff -f lavfi -i "anoisesrc=color=pink:amplitude=0.05:r=48000" -filter_complex "[0]aresample=48000[s];[s]aecho=0.8:0.6:60|110:0.35|0.2[e];[e][1]amix=inputs=2:duration=first:normalize=0,pan=stereo|c0=c0|c1=c0" $M/noisy.wav &
# A white bar that grows 4 pixels every frame, and a tick on every second, for speed ramps.
$F -f lavfi -i "color=c=black:s=960x64:r=30:d=8,format=gray,geq=lum='if(lt(X,N*4),255,0)',format=yuv420p" -c:v libx264 -crf 4 -colorspace bt709 -color_primaries bt709 -color_trc bt709 $M/count.mp4 &
$F -f lavfi -i "aevalsrc='0.8*sin(2*PI*1500*t)*lt(mod(t,1),0.02)*gte(t,0.5)+0.03*sin(2*PI*220*t)':s=48000:d=8" $M/ticks.wav &
# Speech with long pauses and an um, for finding where words really end.
say -o $M/pauses.aiff "I was just tired. My dad had passed away that spring, and I did not want to talk to anybody. [[slnc 1200]] And then, um, it was Christmas Eve. I almost did not come that night. [[slnc 1000]] And she was holding two cups of coffee. [[slnc 1400]] Nobody had noticed me in a long time. [[slnc 900]] I cried through the whole thing, honestly. [[slnc 600]] The parking is kind of confusing. [[slnc 900]] Now I am the one in the parking lot."
$F -i $M/pauses.aiff -ar 48000 -ac 2 $M/pauses.wav &
$F -f lavfi -i "sine=frequency=1000:sample_rate=48000:duration=10" -af "volume=0.8,pan=stereo|c0=c0|c1=0*c0" $M/tone.wav &
$F -f lavfi -i "color=c=0x808080:s=1280x720:r=30:d=4" -c:v libx264 -pix_fmt yuv420p -colorspace bt709 -color_primaries bt709 -color_trc bt709 $M/gray.mp4 &
$F -f lavfi -i "color=c=0xC03020:s=1280x720:r=30:d=4" -vf "scale=out_color_matrix=bt709" -c:v libx264 -pix_fmt yuv420p -colorspace bt709 -color_primaries bt709 -color_trc bt709 $M/red.mp4 &
wait
# Two cameras of the same talk: B starts 2.35 s later and is noisier. Each picture counts its own frames.
$F -f lavfi -i "testsrc2=s=1920x1080:r=30000/1001:d=19" -i $M/talk.wav -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 192k -shortest $M/camA.mov &
$F -f lavfi -i "testsrc=s=1920x1080:r=30000/1001:d=16" -ss 2.35 -i $M/noisy.wav -map 0:v -map 1:a -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 192k -shortest $M/camB.mov &
$F -f lavfi -i "testsrc2=s=640x360:r=24:d=3" -f lavfi -i "sine=440:d=3" -c:v libvpx-vp9 -deadline realtime -c:a libopus $M/web.webm &
wait; touch $M/done
