<?php

declare(strict_types=1);

use EngineScript\Dashboard\API\Controllers\CacheController;
use EngineScript\Dashboard\API\Controllers\OpcacheStandIn;

/**
 * The FastCGI cache's directory is a temporary one, and OPcache is a stand-in
 * (OpcacheStandIn). The integration suite uses the real ones on a server.
 */
final class CacheControllerTest extends EsTestCase
{
    private const string SIZE_COMMAND = 'du -sh /var/cache/nginx';

    private const string CLEAR_COMMAND = 'find /var/cache/nginx -type f -delete';

    protected function tearDown(): void
    {
        CacheController::useFastCgiDirectory(null);
        OpcacheStandIn::reset();
        parent::tearDown();
    }

    /**
     * @return array<string, mixed>
     */
    private function cacheStatus(): array
    {
        $result = $this->respond(fn() => $this->controller(CacheController::class)->getStatus());
        self::assertSame(200, $result['status']);
        self::assertIsArray($result['json']);

        return $result['json'];
    }

    /**
     * @param array<string, mixed> $query
     * @return array{status: int, json: mixed, body: string}
     */
    private function clear(array $query = [], string $body = ''): array
    {
        $server = ['REQUEST_METHOD' => 'POST'] + ($body === '' ? [] : ['CONTENT_TYPE' => 'application/json']);
        $request = esTestRequest($server, $query, [], $body);

        return $this->respond(fn() => $this->controller(CacheController::class, $request)->clear());
    }

    public function testRedisIsFlushedAndTheClearIsLogged(): void
    {
        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock FLUSHALL' => 'OK'];
        $result = $this->clear(['type' => 'redis']);

        self::assertSame(200, $result['status']);
        self::assertSame(
            ['success' => true, 'cleared' => ['redis'], 'results' => ['redis' => ['success' => true, 'message' => 'Redis cache cleared successfully']]],
            $result['json']
        );
        self::assertStringContainsString('Cache cleared - Redis cache flushed successfully', $this->logLines()[0]);
    }

    public function testAFailedFlushIsReportedAndNotLogged(): void
    {
        foreach ([false, 'ERR unknown command', ''] as $output) {
            $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock FLUSHALL' => $output];
            $result = $this->clear(['type' => 'redis']);
            self::assertFalse($result['json']['success'], var_export($output, true));
            self::assertSame(['success' => false, 'message' => 'Failed to clear Redis cache'], $result['json']['results']['redis']);
        }

        self::assertSame([], $this->logLines());
    }

    public function testTypesComeFromTheJsonBodyWhenTheQueryHasNone(): void
    {
        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock FLUSHALL' => 'OK'];

        self::assertSame(['redis'], $this->clear([], '{"types":["redis", 7, "REDIS"]}')['json']['cleared']);
        self::assertSame(['redis'], $this->clear([], '{"type":" Redis ,"}')['json']['cleared']);
        self::assertSame(['redis'], $this->clear([], '{"types":["redis"],"type":"opcache"}')['json']['cleared'], 'types wins');
    }

    public function testNamesIgnoreCaseAndSurroundingSpacesAndRepeats(): void
    {
        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock FLUSHALL' => 'OK'];

        self::assertSame(['redis'], $this->clear(['type' => " REDIS ,redis\n"])['json']['cleared']);
    }

    public function testUnknownTypesAreIgnoredWithAWarning(): void
    {
        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock FLUSHALL' => 'OK'];
        $result = $this->clear(['type' => 'redis,Foo,../x,foo']);

        self::assertSame(['redis'], $result['json']['cleared']);
        self::assertSame(
            ['invalid_types' => ['foo', '../x'], 'message' => 'Some requested cache types were invalid and ignored'],
            $result['json']['warnings']
        );
    }

    public function testNoTypeIsABadRequest(): void
    {
        $required = ['error' => 'Cache type required. Valid types: redis, fastcgi, opcache'];
        $noneValid = ['error' => 'No valid cache types provided. Valid types: redis, fastcgi, opcache'];
        $cases = [
            [[], '', $required],
            [['type' => ''], '', $required],
            [[], '{"types":[]}', $required],
            [['type' => ' , '], '', $noneValid],
        ];

        foreach ($cases as [$query, $body, $expected]) {
            $result = $this->clear($query, $body);
            self::assertSame(400, $result['status'], json_encode([$query, $body]) ?: '');
            self::assertSame($expected, $result['json'], json_encode([$query, $body]) ?: '');
        }
    }

    public function testOnlyUnknownTypesIsABadRequest(): void
    {
        $result = $this->clear(['type' => 'all,memcached']);

        self::assertSame(400, $result['status']);
        self::assertSame(['error' => 'No valid cache types provided. Valid types: redis, fastcgi, opcache'], $result['json']);
        self::assertSame([], $this->runner->calls, 'nothing was run');
    }

    public function testTheFastCgiCacheIsClearedWithTheFixedPathAndLogged(): void
    {
        $directory = $this->makeTemporaryDirectory();
        file_put_contents($directory . '/entry', 'cached');
        CacheController::useFastCgiDirectory($directory);
        $this->runner->answers = [self::CLEAR_COMMAND => ''];

        $result = $this->clear(['type' => 'fastcgi']);

        self::assertSame(['success' => true, 'message' => 'FastCGI cache cleared successfully'], $result['json']['results']['fastcgi']);
        self::assertSame([self::CLEAR_COMMAND], array_column($this->runner->calls, 'display'));
        self::assertFileExists($directory . '/entry', 'the checked directory never reaches the command');
        self::assertStringContainsString('Cache cleared - FastCGI cache cleared successfully', $this->logLines()[0]);
    }

    public function testAFailedFastCgiClearIsReportedAndNotLogged(): void
    {
        CacheController::useFastCgiDirectory($this->makeTemporaryDirectory());

        $result = $this->clear(['type' => 'fastcgi']);

        self::assertFalse($result['json']['success']);
        self::assertSame(['success' => false, 'message' => 'Failed to clear FastCGI cache'], $result['json']['results']['fastcgi']);
        self::assertSame([], $this->logLines());
    }

    public function testAFastCgiCacheThatIsMissingOrNotADirectoryRunsNothing(): void
    {
        $file = $this->makeTemporaryDirectory() . '/file';
        CacheController::useFastCgiDirectory($file);
        self::assertSame(
            ['success' => true, 'message' => 'FastCGI cache directory does not exist (nothing to clear)'],
            $this->clear(['type' => 'fastcgi'])['json']['results']['fastcgi']
        );

        file_put_contents($file, '');
        self::assertSame(
            ['success' => false, 'message' => 'FastCGI cache path exists but is not a directory'],
            $this->clear(['type' => 'fastcgi'])['json']['results']['fastcgi']
        );
        self::assertSame([], $this->runner->calls);
    }

    public function testFastCgiStatusReadsTheSize(): void
    {
        CacheController::useFastCgiDirectory($this->makeTemporaryDirectory());
        $available = ['available' => true, 'path' => '/var/cache/nginx'];

        self::assertSame($available + ['size' => 'Unknown'], $this->cacheStatus()['fastcgi'], 'du failed');
        foreach (["12M\t/var/cache/nginx" => '12M', '' => 'Unknown', "0\t/var/cache/nginx" => 'Unknown'] as $output => $size) {
            $this->runner->answers = [self::SIZE_COMMAND => $output];
            self::assertSame($available + ['size' => $size], $this->cacheStatus()['fastcgi'], $output);
        }
    }

    public function testFastCgiStatusWithoutTheDirectory(): void
    {
        CacheController::useFastCgiDirectory($this->makeTemporaryDirectory() . '/missing');

        self::assertSame(['available' => false, 'reason' => 'FastCGI cache directory not found'], $this->cacheStatus()['fastcgi']);
        self::assertNotContains(self::SIZE_COMMAND, array_column($this->runner->calls, 'display'));
    }

    public function testOpcacheIsResetAndTheClearIsLogged(): void
    {
        OpcacheStandIn::$installed = true;
        OpcacheStandIn::$resets = true;

        $result = $this->clear(['type' => 'opcache']);

        self::assertSame(['success' => true, 'message' => 'OPcache cleared successfully'], $result['json']['results']['opcache']);
        self::assertStringContainsString('Cache cleared - OPcache reset successfully', $this->logLines()[0]);
    }

    public function testAMissingOpcacheOrAFailedResetIsReportedAndNotLogged(): void
    {
        $missing = $this->clear(['type' => 'opcache']);
        OpcacheStandIn::$installed = true;
        $failed = $this->clear(['type' => 'opcache']);

        self::assertSame(['success' => false, 'message' => 'OPcache extension not available'], $missing['json']['results']['opcache']);
        self::assertSame(['success' => false, 'message' => 'Failed to reset OPcache'], $failed['json']['results']['opcache']);
        self::assertSame([], $this->logLines());
    }

    public function testOpcacheStatusPicksItsFields(): void
    {
        OpcacheStandIn::$installed = true;
        OpcacheStandIn::$status = [
            'opcache_enabled' => true,
            'memory_usage' => ['used_memory' => 10, 'free_memory' => 20, 'wasted_memory' => 0, 'current_wasted_percentage' => 0],
            'opcache_statistics' => ['num_cached_scripts' => 3, 'hits' => 4],
        ];

        self::assertSame(
            [
                'available' => true,
                'enabled' => true,
                'memory_usage' => ['used_memory' => 10, 'free_memory' => 20, 'wasted_memory' => 0],
                'statistics' => ['num_cached_scripts' => 3, 'hits' => 4, 'misses' => null],
            ],
            $this->cacheStatus()['opcache']
        );

        OpcacheStandIn::$status = ['cache_full' => false];
        self::assertSame(
            ['available' => true, 'enabled' => false, 'memory_usage' => null, 'statistics' => null],
            $this->cacheStatus()['opcache']
        );
    }

    public function testOpcacheStatusWithoutOpcacheOrWithoutFigures(): void
    {
        self::assertSame(['available' => false, 'reason' => 'OPcache extension not available'], $this->cacheStatus()['opcache']);

        OpcacheStandIn::$installed = true;
        foreach ([false, []] as $status) {
            OpcacheStandIn::$status = $status;
            self::assertSame(['available' => false, 'reason' => 'Unable to get OPcache status'], $this->cacheStatus()['opcache']);
        }
    }

    public function testStatusReadsRedisMemory(): void
    {
        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock INFO memory' => "# Memory\r\nused_memory:1031336\r\nused_memory_human:1007.16K\r\nused_memory_rss:9000\r\n"];
        $result = $this->respond(fn() => $this->controller(CacheController::class)->getStatus());

        self::assertSame(200, $result['status']);
        self::assertSame(['available' => true, 'used_memory' => 1031336, 'used_memory_human' => '1007.16K'], $result['json']['redis']);
    }

    public function testRedisStatusWithoutRedisOrWithoutFigures(): void
    {
        $result = $this->respond(fn() => $this->controller(CacheController::class)->getStatus());
        self::assertSame(['available' => false, 'reason' => 'Unable to connect to Redis'], $result['json']['redis']);

        $this->runner->answers = ['redis-cli -s /run/redis/redis-server.sock INFO memory' => '# Memory'];
        $result = $this->respond(fn() => $this->controller(CacheController::class)->getStatus());
        self::assertSame(['available' => true, 'used_memory' => null, 'used_memory_human' => null], $result['json']['redis']);
    }
}
