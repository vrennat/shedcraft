#import <AVFoundation/AVFoundation.h>
#include "ShedDSP.h"

// Player stops and detaches the node before destroying the graph. Only the
// raw pointer crosses into the render block, never a Swift closure context.
AVAudioSourceNode *shedSourceNode(AudioTransportGraph *graph, AVAudioFormat *format) {
  return [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:
      ^OSStatus(BOOL *, const AudioTimeStamp *, AVAudioFrameCount n, AudioBufferList *list) {
        if (!list || list->mNumberBuffers != 2 || n > INT32_MAX)
          return kAudio_ParamError;
        auto &left = list->mBuffers[0];
        auto &right = list->mBuffers[1];
        if (!left.mData || !right.mData || left.mDataByteSize < n * sizeof(float) ||
            right.mDataByteSize < n * sizeof(float))
          return kAudio_ParamError;
        shedRender(graph, static_cast<float *>(left.mData),
                   static_cast<float *>(right.mData), int(n));
        return noErr;
      }];
}
