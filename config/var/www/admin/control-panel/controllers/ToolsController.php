<?php

/**
 * EngineScript Admin Dashboard - Tools Controller
 *
 * Reports which optional admin tools are installed.
 *
 * @package EngineScript\Dashboard\API\Controllers
 */

declare(strict_types=1);

namespace EngineScript\Dashboard\API\Controllers;

/**
 * Tools Controller
 *
 * phpMyAdmin is installed with INSTALL_PHPMYADMIN=1 (on by default) and Adminer with
 * INSTALL_ADMINER=1 (off by default), so the dashboard shows their cards by this answer.
 *
 * @psalm-api
 */
final class ToolsController extends BaseController
{
    private const string ADMINER_INDEX = '/var/www/admin/tools/adminer/index.php';

    private const string PHPMYADMIN_INDEX = '/var/www/admin/tools/phpmyadmin/index.php';

    /**
     * Which optional tools are installed
     *
     * Endpoint: GET /tools/status
     *
     * @return void Outputs JSON response
     * @psalm-api
     */
    public function getStatus(): void
    {
        $this->response->success([
            'adminer' => is_file(self::ADMINER_INDEX),
            'phpmyadmin' => is_file(self::PHPMYADMIN_INDEX),
        ]);
    }
}
