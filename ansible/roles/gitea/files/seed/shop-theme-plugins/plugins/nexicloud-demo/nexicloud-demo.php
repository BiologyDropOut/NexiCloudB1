<?php
/**
 * Plugin Name: NexiCloud Demo
 * Description: Bannière d'information affichée en pied de page de la boutique.
 * Version: 1.0.0
 * Author: ArchiSIO
 * License: MIT
 */

defined( 'ABSPATH' ) || exit;

// Texte affiché dans la bannière : le modifier suffit pour tester la chaîne CI/CD.
const NEXICLOUD_DEMO_BANNER = 'Livraison offerte dès 50 € d\'achat';

add_action(
	'wp_footer',
	static function () {
		printf(
			'<div class="nexicloud-demo-banner" style="position:fixed;bottom:0;left:0;right:0;padding:.6rem;text-align:center;background:#1d2433;color:#fff;font:14px system-ui,sans-serif;z-index:9999">%s</div>',
			esc_html( NEXICLOUD_DEMO_BANNER )
		);
	}
);
