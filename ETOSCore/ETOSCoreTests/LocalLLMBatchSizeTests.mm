#import <XCTest/XCTest.h>
#include "../ETOSCore/LocalLLMBridge/ETOSLocalLLMBatchSizes.h"

using etos_local_llm_bridge::resolve_generation_batch_sizes;

@interface LocalLLMBatchSizeTests : XCTestCase
@end

@implementation LocalLLMBatchSizeTests

- (void)testWatchAutomaticBatches {
    const auto automatic = resolve_generation_batch_sizes(1024, 0, 0, 512, true);
    XCTAssertEqual(automatic.batch, 64u);
    XCTAssertEqual(automatic.ubatch, 64u);

    const auto logical = resolve_generation_batch_sizes(1024, 256, 0, 512, true);
    XCTAssertEqual(logical.batch, 256u);
    XCTAssertEqual(logical.ubatch, 64u);

    const auto physical = resolve_generation_batch_sizes(1024, 0, 128, 512, true);
    XCTAssertEqual(physical.batch, 128u);
    XCTAssertEqual(physical.ubatch, 128u);
}

- (void)testExplicitBatchesRespectContextAndLogicalBatch {
    const auto larger = resolve_generation_batch_sizes(1024, 256, 128, 512, true);
    XCTAssertEqual(larger.batch, 256u);
    XCTAssertEqual(larger.ubatch, 128u);

    const auto small = resolve_generation_batch_sizes(32, 128, 256, 512, true);
    XCTAssertEqual(small.batch, 32u);
    XCTAssertEqual(small.ubatch, 32u);
}

- (void)testOtherPlatformsRetainBackendDefaultMicrobatch {
    const auto automatic = resolve_generation_batch_sizes(2048, 0, 0, 512, false);
    XCTAssertEqual(automatic.batch, 128u);
    const auto larger = resolve_generation_batch_sizes(2048, 1024, 0, 512, false);
    XCTAssertEqual(larger.ubatch, 512u);
}

@end
