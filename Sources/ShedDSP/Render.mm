#import <AVFoundation/AVFoundation.h>
#include <mach/mach_time.h>
#include "ShedDSP.h"

// Player stops and detaches the node before destroying the graph. Only the
// raw pointer crosses into the render block, never a Swift closure context.
AVAudioSourceNode *shedSourceNode(AudioTransportGraph *graph, AVAudioFormat *format) {
  mach_timebase_info_data_t base;
  mach_timebase_info(&base);
  const double seconds = 1e-9 * base.numer / base.denom;
  return [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:
      ^OSStatus(BOOL *, const AudioTimeStamp *stamp, AVAudioFrameCount n, AudioBufferList *list) {
        if (!list || list->mNumberBuffers != 2 || n > INT32_MAX)
          return kAudio_ParamError;
        auto &left = list->mBuffers[0];
        auto &right = list->mBuffers[1];
        if (!left.mData || !right.mData || left.mDataByteSize < n * sizeof(float) ||
            right.mDataByteSize < n * sizeof(float))
          return kAudio_ParamError;
        const double time = stamp && (stamp->mFlags & kAudioTimeStampHostTimeValid)
                                ? stamp->mHostTime * seconds : 0;
        shedRenderAt(graph, static_cast<float *>(left.mData),
                     static_cast<float *>(right.mData), int(n), time);
        return noErr;
      }];
}

// The capture engine stops and detaches before graph teardown. The first
// stereo pair (or mono input) is borrowed only for this callback.
AVAudioSinkNode *shedSinkNode(AudioTransportGraph *graph, double inputRate) {
  mach_timebase_info_data_t base;
  mach_timebase_info(&base);
  const double seconds = 1e-9 * base.numer / base.denom;
  return [[AVAudioSinkNode alloc] initWithReceiverBlock:
      ^OSStatus(const AudioTimeStamp *stamp, AVAudioFrameCount n, const AudioBufferList *list) {
        if (!list || !list->mNumberBuffers || n > INT32_MAX)
          return kAudio_ParamError;
        const auto &left = list->mBuffers[0];
        const auto &right = list->mBuffers[list->mNumberBuffers > 1 ? 1 : 0];
        if (!left.mData || !right.mData || left.mNumberChannels != 1 ||
            right.mNumberChannels != 1 || left.mDataByteSize < n * sizeof(float) ||
            right.mDataByteSize < n * sizeof(float))
          return kAudio_ParamError;
        const double time = stamp && (stamp->mFlags & kAudioTimeStampHostTimeValid)
                                ? stamp->mHostTime * seconds : 0;
        shedInput(graph, static_cast<const float *>(left.mData),
                  static_cast<const float *>(right.mData), int(n), inputRate, time);
        return noErr;
      }];
}
