/* Copyright (c) 2007 Christopher J. W. Lloyd

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE. */

#import <Foundation/NSXMLNode.h>
#import <Foundation/NSXMLNodeOptions.h>

@class NSXMLDTD, NSURL, NSData, NSMutableArray;

enum {
    NSXMLDocumentXMLKind = 0,
    NSXMLDocumentXHTMLKind = 1,
    NSXMLDocumentHTMLKind = 2,
    NSXMLDocumentTextKind = 3,
};

typedef NSUInteger NSXMLDocumentContentKind;

@interface NSXMLDocument : NSXMLNode {
    NSXMLDocumentContentKind _contentKind;
    NSString *_mimeType;
    NSXMLDTD *_dtd;
}

+ (Class) replacementClassForClass: (Class) aClass;

- (instancetype) initWithRootElement: (NSXMLElement *) element;
- (instancetype) initWithXMLString: (NSString *) string
                           options: (NSUInteger) options
                             error: (NSError **) error;
- (instancetype) initWithData: (NSData *) data
                      options: (NSUInteger) options
                        error: (NSError **) error;
- (instancetype) initWithContentsOfURL: (NSURL *) url
                               options: (NSUInteger) options
                                 error: (NSError **) error;

@property (nonatomic, assign) NSXMLDocumentContentKind documentContentKind;
@property (nonatomic, copy) NSString * version;
@property (nonatomic, copy) NSString * characterEncoding;
@property (nonatomic, copy) NSString * MIMEType;
@property (nonatomic, readonly) BOOL isStandalone;
@property (nonatomic, readonly) NSXMLElement * rootElement;
@property (nonatomic, strong) NSXMLDTD * DTD;
@property (nonatomic, copy) NSString * URI;

- (void) setStandalone: (BOOL) flag;
- (void) setRootElement: (NSXMLNode *) element;

- (void) setChildren: (NSArray *) children;
- (void) addChild: (NSXMLNode *) child;
- (void) insertChild: (NSXMLNode *) child atIndex: (NSUInteger) index;
- (void) insertChildren: (NSArray *) children atIndex: (NSUInteger) index;
- (void) removeChildAtIndex: (NSUInteger) index;
- (void) replaceChildAtIndex: (NSUInteger) index withNode: (NSXMLNode *) node;

- (BOOL) validateAndReturnError: (NSError **) error;

@property (nonatomic, readonly, copy) NSData * XMLData;
- (NSData *) XMLDataWithOptions: (NSUInteger) options;

- (id) objectByApplyingXSLT: (NSData *) xslt
                  arguments: (NSDictionary *) arguments
                      error: (NSError **) error;
- (id) objectByApplyingXSLTAtURL: (NSURL *) url
                       arguments: (NSDictionary *) arguments
                           error: (NSError **) error;
- (id) objectByApplyingXSLTString: (NSString *) string
                        arguments: (NSDictionary *) arguments
                            error: (NSError **) error;

@end
