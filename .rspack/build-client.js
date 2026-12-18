import process from 'node:process';
import {rspack} from '@rspack/core';

process.env.NODE_ENV = 'production';
const {default: config} = await import('../rspack.config.js');

config.output.clean = true;

const stats = await new Promise((resolve, reject) => {
    rspack(config, (error, stats) => {
        if (error)
            return reject(error);
        
        resolve(stats);
    });
});

if (stats.hasErrors())
    throw Error(stats.toString({preset: 'errors-only'}));
