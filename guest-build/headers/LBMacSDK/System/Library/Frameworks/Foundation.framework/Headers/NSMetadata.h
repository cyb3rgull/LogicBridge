#import <Foundation/NSObject.h>
#import <Foundation/NSDate.h>

@class NSString, NSArray, NSDictionary, NSPredicate, NSMetadataQuery;
@class NSMetadataItem, NSMetadataQueryAttributeValueTuple, NSMetadataQueryResultGroup;

FOUNDATION_EXPORT NSString * const NSMetadataQueryDidStartGatheringNotification;
FOUNDATION_EXPORT NSString * const NSMetadataQueryGatheringProgressNotification;
FOUNDATION_EXPORT NSString * const NSMetadataQueryDidFinishGatheringNotification;
FOUNDATION_EXPORT NSString * const NSMetadataQueryDidUpdateNotification;
FOUNDATION_EXPORT NSString * const NSMetadataQueryResultContentRelevanceAttribute;
FOUNDATION_EXPORT NSString * const NSMetadataQueryUbiquitousDocumentsScope;
FOUNDATION_EXPORT NSString * const NSMetadataQueryUbiquitousDataScope;
FOUNDATION_EXPORT NSString * const NSMetadataItemFSNameKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemDisplayNameKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemURLKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemPathKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemFSSizeKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemFSCreationDateKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemFSContentChangeDateKey;
FOUNDATION_EXPORT NSString * const NSMetadataItemIsUbiquitousKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemHasUnresolvedConflictsKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemIsDownloadedKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemIsDownloadingKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemIsUploadedKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemIsUploadingKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemPercentDownloadedKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemPercentUploadedKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemDownloadingStatusKey;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemDownloadingStatusNotDownloaded;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemDownloadingStatusDownloaded;
FOUNDATION_EXPORT NSString * const NSMetadataUbiquitousItemDownloadingStatusCurrent;
FOUNDATION_EXPORT NSString * const NSMetadataQueryLocalComputerScope;
FOUNDATION_EXPORT NSString * const NSMetadataQueryNetworkScope;
FOUNDATION_EXPORT NSString * const NSMetadataQueryIndexedLocalComputerScope;
FOUNDATION_EXPORT NSString * const NSMetadataQueryIndexedNetworkScope;

@protocol NSMetadataQueryDelegate <NSObject>
@optional

- (id)metadataQuery:(NSMetadataQuery *)query replacementObjectForResultObject:(NSMetadataItem *)result;
- (id)metadataQuery:(NSMetadataQuery *)query replacementValueForAttribute:(NSString *)attrName value:(id)attrValue;

@end

@interface NSMetadataQuery : NSObject

- (id)init;
@property (nonatomic, strong) id <NSMetadataQueryDelegate> delegate;
@property (nonatomic, copy) NSPredicate * predicate;
- (NSArray *)sortDescriptors;
- (void)setSortDescriptors:(NSArray *)descriptors;
@property (nonatomic, copy) NSArray * valueListAttributes;
@property (nonatomic, copy) NSArray * groupingAttributes;
@property (nonatomic, assign) NSTimeInterval notificationBatchingInterval;
@property (nonatomic, copy) NSArray * searchScopes;
- (BOOL)startQuery;
- (void)stopQuery;
@property (nonatomic, readonly) BOOL isStarted;
@property (nonatomic, readonly) BOOL isGathering;
@property (nonatomic, readonly) BOOL isStopped;
- (void)disableUpdates;
- (void)enableUpdates;
@property (nonatomic, readonly) NSUInteger resultCount;
- (id)resultAtIndex:(NSUInteger)idx;
@property (nonatomic, readonly, copy) NSArray * results;
- (NSUInteger)indexOfResult:(id)result;
@property (nonatomic, readonly, copy) NSDictionary * valueLists;
@property (nonatomic, readonly, copy) NSArray * groupedResults;
- (id)valueOfAttribute:(NSString *)attrName forResultAtIndex:(NSUInteger)idx;

@end

@interface NSMetadataItem : NSObject

- (id)valueForAttribute:(NSString *)key;
- (NSDictionary *)valuesForAttributes:(NSArray *)keys;
@property (nonatomic, readonly, copy) NSArray * attributes;

@end

@interface NSMetadataQueryAttributeValueTuple : NSObject

@property (nonatomic, readonly, copy) NSString * attribute;
@property (nonatomic, readonly) id value;
@property (nonatomic, readonly) NSUInteger count;

@end

@interface NSMetadataQueryResultGroup : NSObject

@property (nonatomic, readonly, copy) NSString * attribute;
@property (nonatomic, readonly) id value;
@property (nonatomic, readonly, copy) NSArray * subgroups;
@property (nonatomic, readonly) NSUInteger resultCount;
- (id)resultAtIndex:(NSUInteger)idx;
@property (nonatomic, readonly, copy) NSArray * results;

@end
