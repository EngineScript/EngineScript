<?php

declare(strict_types=1);

use EngineScript\Dashboard\API\Controllers\ToolsController;

final class ToolsControllerTest extends EsTestCase
{
    public function testEachOptionalToolIsReported(): void
    {
        $result = $this->respond(fn() => $this->controller(ToolsController::class)->getStatus());

        self::assertSame(200, $result['status']);
        self::assertSame([
            'adminer' => is_file('/var/www/admin/tools/adminer/index.php'),
            'phpmyadmin' => is_file('/var/www/admin/tools/phpmyadmin/index.php'),
        ], $result['json']);
    }
}
