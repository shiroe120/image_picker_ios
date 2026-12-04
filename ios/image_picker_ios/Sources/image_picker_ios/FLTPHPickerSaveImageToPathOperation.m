// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Flutter/Flutter.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "FLTPHPickerSaveImageToPathOperation.h"

#import <os/log.h>

API_AVAILABLE(ios(14))
@interface FLTPHPickerSaveImageToPathOperation ()

@property(strong, nonatomic) PHPickerResult *result;
@property(strong, nonatomic) NSNumber *maxHeight;
@property(strong, nonatomic) NSNumber *maxWidth;
@property(strong, nonatomic) NSNumber *desiredImageQuality;
@property(assign, nonatomic) BOOL requestFullMetadata;
@property(strong, nonatomic) NSMutableArray<NSString *> *attemptLog;

- (void)loadImageFromProvider:(NSItemProvider *)provider API_AVAILABLE(ios(14));
- (void)tryDataAtIndex:(NSUInteger)index
           identifiers:(NSArray<NSString *> *)identifiers
              provider:(NSItemProvider *)provider API_AVAILABLE(ios(14));
- (void)tryFileAtIndex:(NSUInteger)index
           identifiers:(NSArray<NSString *> *)identifiers
              provider:(NSItemProvider *)provider API_AVAILABLE(ios(14));
- (void)tryObjectWithProvider:(NSItemProvider *)provider API_AVAILABLE(ios(14));

@end

@implementation FLTPHPickerSaveImageToPathOperation {
  BOOL executing;
  BOOL finished;
  FLTGetSavedPath getSavedPath;
}

- (instancetype)initWithResult:(PHPickerResult *)result
                     maxHeight:(NSNumber *)maxHeight
                      maxWidth:(NSNumber *)maxWidth
           desiredImageQuality:(NSNumber *)desiredImageQuality
                  fullMetadata:(BOOL)fullMetadata
                savedPathBlock:(FLTGetSavedPath)savedPathBlock API_AVAILABLE(ios(14)) {
  if (self = [super init]) {
    if (result) {
      self.result = result;
      self.maxHeight = maxHeight;
      self.maxWidth = maxWidth;
      self.desiredImageQuality = desiredImageQuality;
      self.requestFullMetadata = fullMetadata;
      getSavedPath = savedPathBlock;
      executing = NO;
      finished = NO;
    } else {
      return nil;
    }
    return self;
  } else {
    return nil;
  }
}

- (BOOL)isConcurrent {
  return YES;
}

- (BOOL)isExecuting {
  return executing;
}

- (BOOL)isFinished {
  return finished;
}

- (void)setFinished:(BOOL)isFinished {
  [self willChangeValueForKey:@"isFinished"];
  self->finished = isFinished;
  [self didChangeValueForKey:@"isFinished"];
}

- (void)setExecuting:(BOOL)isExecuting {
  [self willChangeValueForKey:@"isExecuting"];
  self->executing = isExecuting;
  [self didChangeValueForKey:@"isExecuting"];
}

- (void)completeOperationWithPath:(NSString *)savedPath error:(FlutterError *)error {
  getSavedPath(savedPath, error);
  [self setExecuting:NO];
  [self setFinished:YES];
}

- (void)start {
  if ([self isCancelled]) {
    [self setFinished:YES];
    return;
  }
  if (@available(iOS 14, *)) {
    [self setExecuting:YES];

    // This supports uniform types that conform to UTTypeImage.
    // This includes UTTypeHEIC, UTTypeHEIF, UTTypeLivePhoto, UTTypeICO, UTTypeICNS, UTTypePNG
    // UTTypeGIF, UTTypeJPEG, UTTypeWebP, UTTypeTIFF, UTTypeBMP, UTTypeSVG, UTTypeRAWImage
    if ([self.result.itemProvider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
      [self loadImageFromProvider:self.result.itemProvider];
    } else if ([self.result.itemProvider
                   // This supports uniform types that conform to UTTypeMovie.
                   // This includes kUTTypeVideo, kUTTypeMPEG4, public.3gpp, kUTTypeMPEG,
                   // public.3gpp2, public.avi, kUTTypeQuickTimeMovie.
                   hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
      [self processVideo];
    } else {
      FlutterError *flutterError = [FlutterError errorWithCode:@"invalid_source"
                                                       message:@"Invalid media source."
                                                       details:nil];
      [self completeOperationWithPath:nil error:flutterError];
    }
  } else {
    [self setFinished:YES];
  }
}

#pragma mark - Image loading

/// 按 provider 实际登记的具体类型加载图片数据。
/// iOS 16/17/18 上直接用抽象类型 public.image 调 loadDataRepresentation 会失败
/// （NSItemProviderErrorDomain -1000, "No loader block available for type public.png"），
/// 这里改成按具体类型（public.png / public.jpeg / public.heic ...）逐个尝试。
- (void)loadImageFromProvider:(NSItemProvider *)provider API_AVAILABLE(ios(14)) {
  NSLog(@"[image_picker_ios] registeredTypes=%@", provider.registeredTypeIdentifiers);
  self.attemptLog = [NSMutableArray array];

  NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
  for (NSString *identifier in provider.registeredTypeIdentifiers) {
    UTType *type = [UTType typeWithIdentifier:identifier];
    if (type != nil && [type conformsToType:UTTypeImage]) {
      [identifiers addObject:identifier];
    }
  }
  // 兜底：provider 只暴露抽象类型时，仍然尝试一次 public.image。
  if (identifiers.count == 0) {
    [identifiers addObject:UTTypeImage.identifier];
  }

  [self tryDataAtIndex:0 identifiers:identifiers provider:provider];
}

- (void)tryDataAtIndex:(NSUInteger)index
           identifiers:(NSArray<NSString *> *)identifiers
              provider:(NSItemProvider *)provider API_AVAILABLE(ios(14)) {
  if (index >= identifiers.count) {
    // 具体类型的数据表示全部失败，尝试文件表示。
    [self tryFileAtIndex:0 identifiers:identifiers provider:provider];
    return;
  }

  NSString *identifier = identifiers[index];
  [provider loadDataRepresentationForTypeIdentifier:identifier
                                  completionHandler:^(NSData *_Nullable data,
                                                      NSError *_Nullable error) {
                                    if (data.length > 0) {
                                      [self processImage:data];
                                    } else {
                                      [self.attemptLog
                                          addObject:[NSString
                                                        stringWithFormat:@"data(%@)=%@", identifier,
                                                                         error.localizedDescription
                                                                             ?: @"nil"]];
                                      [self tryDataAtIndex:index + 1
                                               identifiers:identifiers
                                                  provider:provider];
                                    }
                                  }];
}

- (void)tryFileAtIndex:(NSUInteger)index
           identifiers:(NSArray<NSString *> *)identifiers
              provider:(NSItemProvider *)provider API_AVAILABLE(ios(14)) {
  if (index >= identifiers.count) {
    // 文件表示也全部失败，最后回退到 UIImage。
    [self tryObjectWithProvider:provider];
    return;
  }

  NSString *identifier = identifiers[index];
  [provider loadFileRepresentationForTypeIdentifier:identifier
                                  completionHandler:^(NSURL *_Nullable url,
                                                      NSError *_Nullable error) {
                                    // url 只在回调内有效，必须立即读成 Data。
                                    NSData *data =
                                        url != nil ? [NSData dataWithContentsOfURL:url] : nil;
                                    if (data.length > 0) {
                                      [self processImage:data];
                                    } else {
                                      [self.attemptLog
                                          addObject:[NSString
                                                        stringWithFormat:@"file(%@)=%@", identifier,
                                                                         error.localizedDescription
                                                                             ?: @"nil"]];
                                      [self tryFileAtIndex:index + 1
                                               identifiers:identifiers
                                                  provider:provider];
                                    }
                                  }];
}

- (void)tryObjectWithProvider:(NSItemProvider *)provider API_AVAILABLE(ios(14)) {
  [provider loadObjectOfClass:[UIImage class]
            completionHandler:^(id<NSItemProviderReading> _Nullable object,
                                NSError *_Nullable error) {
              if ([object isKindOfClass:[UIImage class]]) {
                NSData *pngData = UIImagePNGRepresentation((UIImage *)object);
                if (pngData.length > 0) {
                  [self processImage:pngData];
                  return;
                }
              }

              FlutterError *flutterError =
                  [FlutterError
                      errorWithCode:@"invalid_image"
                            message:[NSString
                                        stringWithFormat:@"tarran-fork failed; types=[%@]; attempts=[%@]; "
                                                         @"object=%@",
                                                         [provider.registeredTypeIdentifiers
                                                             componentsJoinedByString:@","],
                                                         [self.attemptLog
                                                             componentsJoinedByString:@" | "],
                                                         error.localizedDescription ?: @"nil"]
                            details:error.domain];
              [self completeOperationWithPath:nil error:flutterError];
            }];
}

/// Processes the image.
- (void)processImage:(NSData *)pickerImageData API_AVAILABLE(ios(14)) {
  UIImage *localImage = [[UIImage alloc] initWithData:pickerImageData];

  if (self.maxWidth != nil || self.maxHeight != nil) {
    localImage = [FLTImagePickerImageUtil scaledImage:localImage
                                             maxWidth:self.maxWidth
                                            maxHeight:self.maxHeight
                                  isMetadataAvailable:YES];
  }
  // maxWidth and maxHeight are used only for GIF images.
  NSString *savedPath =
      [FLTImagePickerPhotoAssetUtil saveImageWithOriginalImageData:pickerImageData
                                                             image:localImage
                                                          maxWidth:self.maxWidth
                                                         maxHeight:self.maxHeight
                                                      imageQuality:self.desiredImageQuality];
  [self completeOperationWithPath:savedPath error:nil];
}

/// Processes the video.
- (void)processVideo API_AVAILABLE(ios(14)) {
  NSString *typeIdentifier = self.result.itemProvider.registeredTypeIdentifiers.firstObject;
  [self.result.itemProvider
      loadFileRepresentationForTypeIdentifier:typeIdentifier
                            completionHandler:^(NSURL *_Nullable videoURL,
                                                NSError *_Nullable error) {
                              if (error != nil) {
                                FlutterError *flutterError =
                                    [FlutterError errorWithCode:@"invalid_image"
                                                        message:error.localizedDescription
                                                        details:error.domain];
                                [self completeOperationWithPath:nil error:flutterError];
                                return;
                              }

                              NSURL *destination =
                                  [FLTImagePickerPhotoAssetUtil saveVideoFromURL:videoURL];
                              if (destination == nil) {
                                [self
                                    completeOperationWithPath:nil
                                                        error:[FlutterError
                                                                  errorWithCode:
                                                                      @"flutter_image_picker_copy_"
                                                                      @"video_error"
                                                                        message:@"Could not cache "
                                                                                @"the video file."
                                                                        details:nil]];
                                return;
                              }

                              [self completeOperationWithPath:[destination path] error:nil];
                            }];
}

@end
