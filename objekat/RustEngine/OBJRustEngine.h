//
//  OBJRustEngine.h
//  objekat
//
//  The Rust engine behind the app's one engine seam, `--engine=rust` (OFF by default: without the argument nothing
//  here is ever built). It STANDS IN for `OBJEngineCore`: it answers the messages it knows, and every other message
//  of `OBJEngineCore` is noted once in the log and answers a neutral value (0, NO, nil) — the list of those names is
//  what remains to be wired (docs/branchement_moteur_rust.md). It knows no gesture: it receives the whole document.
//

#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class OBJEngineCore;

@interface OBJRustEngine : NSObject

/// The stand-in, typed as the engine the app expects. Main thread. One per process, like `OBJEngineCore`.
+ (OBJEngineCore*)makeStandingIn;
/// The one built by `makeStandingIn`, nil under the usual engine.
+ (nullable OBJRustEngine*)current;

/// Any thread, ONE at a time and in order (the caller's serial queue): the project's JSON becomes a graph here, sound
/// files read included; the plugins are then joined on the main thread. A state older than one already asked is skipped.
- (void)openDocument:(NSData*)json folder:(NSString*)folder;
/// The engine has asked for a document (onNeedsDocument) and has not been given it yet.
@property (nonatomic, readonly) BOOL isDocumentAsked;

/// Something the document does not carry has changed (a plugin's latency, a setting that lives outside an instance): the
/// app hands the document over again. Main thread, once per turn at most.
@property (nonatomic, copy, nullable) void (^onNeedsDocument)(void);
/// Whether a document handed over is still being read: the player plays the previous one until then.
@property (nonatomic, copy, nullable) BOOL (^isDocumentInFlight)(void);

/// The document as it stands NOW, for a render: called on the main thread, answers how to write it (called later, from
/// any thread, any number of times) and its folder. With an object: it alone, on a bare Main; `neutral` = without its
/// own fader, window and fades. nil = no project, or no such object.
@property (nonatomic, copy, nullable) NSData* _Nullable (^ _Nullable (^onPhotograph)(NSString* _Nullable objectID, BOOL neutral, NSString* _Nullable * _Nonnull folder))(void);

/// What was not wired yet and was called, by selector, with the count.
- (NSDictionary<NSString*, NSNumber*>*)missingCalls;

@end

NS_ASSUME_NONNULL_END
