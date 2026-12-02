<?php

/**
 * Stand-ins for PHP's OPcache functions, for the unit suite.
 *
 * CacheController calls these functions without a leading backslash, so PHP finds
 * the ones in its namespace first. OPcache's real state depends on the machine.
 */

declare(strict_types=1);

namespace EngineScript\Dashboard\API\Controllers;

/**
 * What the stand-in functions answer; reset() makes OPcache missing again.
 */
final class OpcacheStandIn
{
    public static bool $installed = false;

    public static bool $resets = false;

    /** @var array<string, mixed>|false */
    public static array|false $status = false;

    public static function reset(): void
    {
        self::$installed = false;
        self::$resets = false;
        self::$status = false;
    }
}

function function_exists(string $name): bool
{
    return str_starts_with($name, 'opcache_') ? OpcacheStandIn::$installed : \function_exists($name);
}

function opcache_reset(): bool
{
    return OpcacheStandIn::$resets;
}

/**
 * @return array<string, mixed>|false
 */
function opcache_get_status(bool $includeScripts = true): array|false
{
    return $includeScripts ? false : OpcacheStandIn::$status;
}
